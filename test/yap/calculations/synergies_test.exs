defmodule Yap.Calculations.SynergiesTest do
  use Yap.DataCase, async: true

  alias Yap.{Gems, Trees}
  alias Yap.Builds.Skills
  alias Yap.Calculations.Synergies.{Evidence, Links, Recipes, Sequence}
  alias Yap.Gems.Scaling

  defp catalogues do
    for v <- Trees.versions(), v.version in ["1.0.0c", "1.0.1"] do
      {:ok, tree} = Trees.fetch(v.revision)
      rev = Gems.latest()[Gems.patch(v.version)]
      {:ok, %{"gems" => gems}} = Gems.fetch(rev)
      {tree, gems, rev}
    end
  end

  test "all dependencies have reviewed effects on both exports" do
    rows = catalogues()
    assert length(rows) == 2

    for {_, gems, revision} <- rows do
      ids =
        for {topic, _, _} <- Recipes.topics(),
            {scenario, _} <- Recipes.scenarios(),
            recipe <- Recipes.list(topic, scenario),
            id <- Sequence.keys(recipe),
            uniq: true,
            do: id

      # Starters can also add a supporting spear attack or an enabling curse.
      ids = ids ++ ~w(SkillGemLightningSpear SupportGemLightningInfusion SkillGemDespair)
      assert Enum.sort(ids) == Enum.sort(Evidence.keys())
      assert MapSet.new(ids) == Evidence.verified(gems, revision, ids)

      key = "SkillGemTwister"
      gem = gems[key]
      id = gem["id"]
      data = Scaling.fetch(revision, [id])
      assert Evidence.matches?(key, gem, data)
      refute Evidence.matches?(key, %{"id" => id, "kind" => "skill"}, data)
      refute Evidence.matches?(key, gems["SkillGemTornado"], data)
      refute Evidence.matches?(key, gem, put_in(data, [id, "effects", Access.at(0), "id"], "DifferentSkill"))

      refute Evidence.matches?(
               key,
               gem,
               put_in(data, [id, "effects", Access.at(0), "stat_sets", Access.at(0), "static", "stats"], [])
             )

      refute Evidence.matches?(key, gem, %{})
    end
  end

  test "work back from one effect and don't spend the same charge, stage or kill twice" do
    charge = Sequence.step("generate", [:charge, :wind], "generate both")
    fire = Sequence.step("create", :ground, "spend once", spends: [:charge])
    finish = Sequence.step("finish", :done, "consume wind", needs: [:ground], spends: [:wind])
    graph = %{outcome: :done, steps: [finish, fire, charge]}
    assert {:ok, [^charge, ^fire, ^finish]} = Sequence.resolve(graph, [])
    assert {:ok, [^fire, ^finish]} = Sequence.resolve(graph, [:charge, :wind])

    assert {:error, {:spent, :charge}} =
             Sequence.resolve(%{graph | steps: [charge, fire, %{finish | spends: [:charge]}]}, [])

    assert {:error, {:spent, :charge}} =
             Sequence.resolve(%{graph | steps: [charge, %{fire | spends: [:charge, :charge]}, finish]}, [])

    assert {:error, {:spent, :charge}} =
             Sequence.resolve(%{graph | steps: [charge, fire, %{finish | needs: [:charge, :ground]}]}, [])

    assert {:error, {:missing, :charge}} = Sequence.resolve(%{graph | steps: [finish, fire]}, [])
    assert {:error, {:cycle, _}} = Sequence.resolve(%{graph | steps: [finish, fire, %{charge | needs: [:done]}]}, [])
  end

  test "review the required group together, even if a link is illegal by itself" do
    for {tree, gems, revision} <- catalogues() do
      verified = Evidence.verified(gems, revision, Evidence.keys())
      s = %{"allocated" => %{}}
      pair = Enum.find(Recipes.list(:twister, :boss), &(&1.id == :riposte))
      assert {:ok, %{rows: rows}} = Links.preview(tree, gems, verified, s, "1", pair.steps)
      twister = Enum.find(rows, &(&1["id"] == "SkillGemTwister"))
      assert twister["supports"] == ~w(SupportGemRetort SupportGemLunarBombardment)

      refute Skills.valid?(
               tree,
               gems,
               Map.put(s, "skills", [%{twister | "supports" => ["SupportGemLunarBombardment"]}])
             )

      assert Skills.valid?(
               tree,
               gems,
               Map.put(s, "skills", [%{twister | "supports" => ~w(SupportGemEnduringImpact SupportGemLunarBombardment)}])
             )

      assert {:error, _} = Links.preview(tree, gems, MapSet.delete(verified, "SupportGemRetort"), s, "1", pair.steps)
      simple = hd(Recipes.list(:twister, :boss))

      assert {:error, _} =
               Links.preview(
                 tree,
                 Map.delete(gems, "SkillGemTwister"),
                 MapSet.delete(verified, "SkillGemTwister"),
                 s,
                 "1",
                 simple.steps
               )

      assert {:ok, %{skipped: [_], rows: [_, %{"supports" => []}]}} =
               Links.preview(tree, gems, MapSet.delete(verified, "SupportGemPersistence"), s, "1", simple.steps)
    end
  end

  test "an existing support family is preserved and a third weapon set is never silently added" do
    for {tree, gems, revision} <- catalogues() do
      verified = Evidence.verified(gems, revision, Evidence.keys())
      existing = %{"id" => "SkillGemTwister", "supports" => ["SupportGemScattershot"], "set" => "1"}
      snapshot = %{"allocated" => %{tree.choices["manifold"] => true}, "skills" => [existing]}
      recipe = hd(Recipes.list(:twister, :packs))
      assert {:ok, %{rows: [row | _], skipped: [_]}} = Links.preview(tree, gems, verified, snapshot, "3", recipe.steps)
      assert row == %{existing | "set" => "13"}
      assert Links.active([row], "2") == []

      assert {:ok, %{rows: [row | _]}} =
               Links.preview(tree, gems, verified, %{snapshot | "allocated" => %{}}, "2", recipe.steps)

      assert row == %{existing | "set" => "all"}
    end
  end

  test "every recipe resolves in play order and its consumer cannot create a missing prerequisite" do
    for {topic, _, _} <- Recipes.topics(),
        {scenario, _} <- Recipes.scenarios(),
        recipe <- Recipes.list(topic, scenario) do
      available = [:kill_near_pack, :parried]
      assert {:ok, steps} = Sequence.resolve(recipe, available)
      assert steps == recipe.steps
      assert Enum.uniq_by(steps, & &1.skill) == steps

      for step <- steps do
        assert {:error, {:missing, _}} = Sequence.resolve(%{recipe | steps: steps -- [step]}, available)
      end

      if recipe.fallback do
        alternative = Recipes.get(topic, scenario, recipe.fallback)
        assert alternative.buttons <= recipe.buttons
        assert alternative.id != recipe.id
      end
    end
  end

  test "every reviewed support package fits on a clean copy of both exports" do
    for {tree, gems, revision} <- catalogues() do
      verified = Evidence.verified(gems, revision, Evidence.keys())

      for {topic, _, _} <- Recipes.topics(),
          {scenario, _} <- Recipes.scenarios(),
          recipe <- Recipes.list(topic, scenario) do
        snapshot = %{"allocated" => %{}}
        assert {:ok, %{rows: rows, skipped: []}} = Links.preview(tree, gems, verified, snapshot, "1", recipe.steps)
        assert Skills.valid?(tree, gems, Map.put(snapshot, "skills", rows))
        assert Enum.map(rows, & &1["id"]) == Enum.map(recipe.steps, & &1.skill)
      end
    end
  end

  test "a correct ammo loader cannot attest a missing or altered crossbow attack" do
    for {_, gems, revision} <- catalogues(), key <- ~w(SkillGemPermafrostBolts SkillGemFragmentationRounds) do
      gem = gems[key]
      id = gem["id"]
      data = Scaling.fetch(revision, [id])
      assert Evidence.matches?(key, gem, data)
      [loader, shot | _] = data[id]["effects"]
      refute Evidence.matches?(key, gem, put_in(data, [id, "effects"], [loader]))
      refute Evidence.matches?(key, gem, put_in(data, [id, "effects"], [loader, %{shot | "id" => "UnknownShot"}]))
    end
  end

  test "a reviewed gem also needs the triggered effect that produces its payoff" do
    for {_, gems, revision} <- catalogues(),
        {key, effect} <- [
          {"SkillGemShockwaveTotem", "ShockwaveTotemQuakePlayer"},
          {"SupportGemCatalysingElements", "TriggeredCatalysingDischargeAttackPlayer"},
          {"SupportGemLunarBombardment", "TriggeredLunarBombardmentPlayer"}
        ] do
      gem = gems[key]
      id = gem["id"]
      data = Scaling.fetch(revision, [id])
      assert Evidence.matches?(key, gem, data)
      incomplete = update_in(data, [id, "effects"], &Enum.reject(&1, fn row -> row["id"] == effect end))
      refute Evidence.matches?(key, gem, incomplete)
    end
  end
end
