defmodule Yap.GemScalingTest do
  use Yap.DataCase, async: true

  alias Yap.Gems
  alias Yap.Gems.{Scaling, Snapshot}
  @id "Metadata/Items/Gems/SkillGemExample"
  @revision String.duplicate("e", 40)

  defp sample do
    gem = %{
      "base_item" => %{"id" => @id, "display_name" => "Example", "release_state" => "released"},
      "grants_skills" => ["Spell"],
      "requirement_weights" => %{"strength" => 0, "dexterity" => 0, "intelligence" => 100}
    }

    effect = %{
      "per_level" => %{"3" => %{"costs" => %{"Mana" => 5}}},
      "stat_sets" => [%{"id" => "effect", "per_level" => %{"3" => %{}}, "static" => %{}}],
      "stats" => %{},
      "static" => %{},
      "is_support" => false,
      "active_skill" => %{
        "display_name" => "Test grant",
        "description" => "Fires an arrow",
        "stat_conversions" => %{"spell" => "skill"},
        "weapon_restrictions" => ["Bow"]
      }
    }

    {gem, effect}
  end

  defp catalogue do
    %{"revision" => @revision, "gems" => %{"SkillGemExample" => %{"id" => @id}}} |> JSON.encode!() |> :zlib.gzip()
  end

  def load!(@revision) do
    send(self(), {:read, @revision})
    {gem, effect} = sample()
    if Process.get(:offline), do: raise("offline")
    {%{@id => gem}, %{"Spell" => effect}}
  end

  test "reject missing weights or malformed scaling records even if the outer containers exist" do
    {gem, effect} = sample()

    for invalid <- [
          Map.put(gem, "requirement_weights", nil),
          put_in(gem, ["requirement_weights", "strength"], -1)
        ] do
      assert_raise ArgumentError, fn -> Scaling.extract!(%{@id => invalid}, %{"Spell" => effect}) end
    end

    for invalid <- [
          %{effect | "per_level" => %{}},
          %{effect | "per_level" => %{"3" => nil}},
          %{effect | "stat_sets" => []},
          %{effect | "stat_sets" => [%{}]},
          put_in(effect, ["stat_sets", Access.at(0), "per_level", "3"], "invalid")
        ] do
      assert_raise ArgumentError, fn -> Scaling.extract!(%{@id => gem}, %{"Spell" => invalid}) end
    end
  end

  test "keep useful auxiliary effects and skip a broken placeholder outside the public catalogue" do
    {gem, effect} = sample()
    extra = put_in(gem, ["base_item", "id"], "granted")
    placeholder = %{"base_item" => %{"display_name" => "[DNT] Future", "id" => "unused"}, "grants_skills" => []}
    gems = %{@id => gem, "granted" => extra, "unused" => placeholder}
    data = Scaling.extract!(gems, %{"Spell" => effect}, catalogue())
    assert data[@id] == data["granted"]
    refute Map.has_key?(data, "unused")
    assert hd(data[@id]["effects"])["active_skill"]["stat_conversions"] == %{"spell" => "skill"}
    assert_raise ArgumentError, fn -> Scaling.extract!(Map.delete(gems, @id), %{"Spell" => effect}, catalogue()) end
  end

  test "backfill an installed pin without disturbing the immutable picker or waiting for a new patch" do
    Repo.insert!(%Snapshot{
      revision: @revision,
      patch: "1.0.1",
      version: "1.0.1.3",
      published_at: ~U[2026-12-25 01:00:00Z],
      catalogue: catalogue()
    })

    Process.put(:offline, true)
    assert_raise RuntimeError, ~r/offline/, fn -> Scaling.sync!(__MODULE__) end
    assert_received {:read, @revision}
    assert Scaling.fetch(@revision, [@id]) == %{}
    Process.delete(:offline)
    assert [%{revision: @revision}] = Scaling.sync!(__MODULE__)
    assert_received {:read, @revision}
    assert Scaling.fetch(@revision, [@id])[@id]["weights"]["intelligence"] == 100
    assert Gems.asset(@revision) == catalogue()
    assert Scaling.sync!(__MODULE__) == []
    refute_received {:read, _}
  end

  test "a partial installation is backfilled even when an auxiliary row already exists" do
    on_exit(fn -> :persistent_term.erase({Scaling, :descriptions, @revision}) end)

    Repo.insert!(%Snapshot{
      revision: @revision,
      patch: "1.0.1",
      version: "1.0.1.3",
      published_at: ~U[2026-12-25 01:00:00Z],
      catalogue: catalogue()
    })

    Scaling.install!(@revision, %{"auxiliary" => %{"effects" => []}})
    refute Scaling.grant_description(@revision, "Test grant", "Bow")
    refute Map.has_key?(Scaling.inventory(), @revision)
    assert [%{revision: @revision}] = Scaling.sync!(__MODULE__)
    assert Map.has_key?(Scaling.fetch(@revision, [@id]), @id)
    assert Scaling.grant_description(@revision, "Test grant", "Bow") == "Fires an arrow"
    assert Scaling.inventory()[@revision] == 2
    assert Scaling.sync!(__MODULE__) == []
    assert Scaling.fetch(@revision, ["auxiliary"]) == %{"auxiliary" => %{"effects" => []}}
  end
end
