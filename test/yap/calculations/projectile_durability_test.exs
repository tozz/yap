defmodule Yap.Calculations.ProjectileDurabilityTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gems, Trees}
  alias Yap.Builds.{Plan, Skills}
  alias Yap.Calculations.Interactions
  alias Yap.Calculations.Mechanics.{SocketEffects, SupportStats}
  import Yap.ExploreFixtures, only: [item: 1]
  import Yap.MechanicsFixtures, only: [pins: 0]

  @bow "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow4"
  @stat "support_number_of_additional_uses_before_expiry"
  @tiers [{"SupportGemDurability", 2}, {"SupportGemDurabilityTwo", 3}]

  defp row(id, links \\ []), do: %{"id" => id, "set" => "all", "supports" => links}

  defp fight(pin, rows, bow \\ @bow) do
    {:ok, tree} = Trees.fetch(pin.tree)
    {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)
    plan = Map.merge(Plan.new(tree, "Ranger", false), %{"gem_revision" => pin.gems, "skills" => rows})
    equipment = %{level: 90, items: %{"main1" => item(bow)}}
    {:ok, input} = Calculations.prepare(plan, pin.gear, equipment: equipment)
    input = %{input | attributes: %{"str" => 200, "dex" => 200, "int" => 200}}
    params = %{"mana" => "99999", "action_ms" => "500", "placement_ms" => "500"}
    opts = [scenario: :boss, params: params, fight: :equipped]
    Interactions.project(input, Calculations.evaluate(input), rows, gems, opts).fight
  end

  test "Durability increases the linked object's hit limit and frees actions for more shots" do
    # At 500 ms per action there are 60 slots for placements and attacks.
    # A final rod burst falls outside the window because of the beam delay.
    for pin <- pins(),
        {links, limit, placements} <- [
          {[], 8, 7},
          {["SupportGemDurability"], 10, 6},
          {["SupportGemDurabilityTwo"], 11, 5}
        ] do
      field = fight(pin, [row("SkillGemIceShot"), row("SkillGemTornadoShot", links)])
      assert field.condition =~ "#{limit} interceptions"
      assert field.normal.placements == placements
      assert field.normal.count == 60 - placements

      rod = fight(pin, [row("SkillGemLightningArrow"), row("SkillGemLightningRod", links)])
      assert rod.condition =~ "#{limit} triggers"
      assert rod.normal.rod_uses == placements
      assert rod.normal.count == 60 - placements - 1
    end
  end

  test "a rod cannot lend Durability to the other field, a granted skill or the outgoing arrow" do
    for pin <- pins() do
      {:ok, tree} = Trees.fetch(pin.tree)
      {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)
      arrow = row("SkillGemLightningArrow")
      rod = row("SkillGemLightningRod", ["SupportGemDurabilityTwo"])
      field = fight(pin, [arrow, rod, row("SkillGemTornadoShot", ["SupportGemDurability"])])
      assert field.condition =~ "10 interceptions"
      assert field.condition =~ "11 triggers"
      grant = fight(pin, [arrow, rod], "unique:470")
      assert grant.condition =~ "3 interceptions"
      assert grant.condition =~ "11 triggers"

      for host <- ["SkillGemLightningArrow", "SkillGemIceShot"] do
        rows = [row(host, ["SupportGemDurability"])]
        refute Skills.valid?(tree, gems, %{"skills" => rows, "allocated" => %{}})
      end
    end
  end

  test "a changed support restriction or missing primary input cannot supply extra hits" do
    for pin <- pins(), {key, amount} <- @tiers do
      {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)
      gem = gems[key]
      source = {:support, key}
      data = Gems.Scaling.fetch(pin.gems, [gem["id"]])[gem["id"]]
      [main] = data["effects"]
      assert [proof] = SupportStats.effects(source, gem, [main])
      assert proof.modifies == %{durability: amount}
      assert :combat in proof.capabilities
      refute @stat in SocketEffects.extract(source, gem, data, [proof]).pending
      assert @stat in SocketEffects.extract(source, gem, data, []).pending

      blocked = put_in(main["support_gem"]["excluded_types"], ["Bow"])
      assert SupportStats.effects(source, gem, [blocked]) == []
      assert SupportStats.effects(source, %{gem | "excluded" => ["Bow"]}, [blocked]) == []
      assert SupportStats.effects(source, %{gem | "ignore_minions" => false}, [main]) == []

      changed = put_in(main, ["stat_sets", Access.at(0), "static", "stats", Access.at(0), "id"], "unknown")
      assert SupportStats.effects(source, gem, [changed]) == []
    end
  end
end
