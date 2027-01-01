defmodule Yap.Calculations.SynergyConditionsTest do
  use Yap.DataCase, async: true
  import Yap.MechanicsFixtures, only: [versions: 0]

  alias Yap.{Calculations, Gear, Gems, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.Passives
  alias Yap.Calculations.Synergies.{Checks, Evidence, Links, Recipes, Sequence}
  import Yap.ExploreFixtures

  @staff "base:Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff1"
  @bow "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
  @crossbow "base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1"
  @mace "base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace1"
  @spear "base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1"
  @targe "base:Metadata/Items/Armours/Shields/FourShieldStrDex1"

  # Isolate a passive's own effects from travel nodes and any incidental
  # gains a particular route to it would pick up.
  defp check(v, topic, id, opts) do
    {:ok, tree} = Trees.fetch(v.revision)
    patch = Gems.patch(tree.version)
    revision = Gems.latest()[patch]
    {:ok, %{"gems" => gems}} = Gems.fetch(revision)
    recipe = Recipes.get(topic, :packs, id)
    verified = Evidence.verified(gems, revision, Sequence.keys(recipe))

    existing =
      for {skill, links} <- opts[:links] || [] do
        %{"id" => skill, "set" => "1", "supports" => links}
      end

    plan = Plan.new(tree, "Huntress", false) |> Map.put("skills", existing)
    {:ok, links} = Links.preview(tree, gems, verified, plan, "1", recipe.steps)
    plan = Map.merge(plan, %{"skills" => links.rows, "gem_revision" => revision})
    slot = if opts[:uncertain], do: "ring2", else: "boots"
    base = if opts[:uncertain], do: ring(), else: "base:Metadata/Items/Armours/Boots/FourBootsInt1"
    attributes = item(base, %{"dex" => 240, "str" => 240, "int" => 240})
    gear = Map.put(opts[:gear] || %{}, slot, attributes)
    {:ok, input} = Calculations.prepare(plan, Gear.latest()[patch], equipment: %{level: 100, items: gear})
    pins = Map.new(opts[:pins] || [], &{&1, true})
    {passives, []} = Passives.resolve(tree, input.gear, tree.classes["Huntress"], nil, pins)
    missing = for key <- opts[:missing] || [], do: gems[key]["id"]

    input = %{
      input
      | passives: passives,
        unresolved: Enum.map(missing, &{:skill, &1}),
        scaling: Map.drop(input.scaling, missing)
    }

    report = Calculations.evaluate(input)
    assert report.blocked == %{}
    refute report.hand_conflict
    cost = Links.cost(links.rows, gems, input)
    {_, issues} = Checks.evaluate(recipe, :packs, input, report, cost)
    issues
  end

  defp blocked?(issues), do: Keyword.has_key?(issues, :blocked)
  defp says?(issues, words), do: Enum.any?(issues, fn {_, reason} -> reason =~ words end)

  test "an active support with missing scaling cannot silently enable an interaction" do
    for v <- versions() do
      issues =
        check(v, :twister, :fire,
          gear: %{"main1" => item(@spear)},
          links: [{"SkillGemExplosiveSpear", ["SupportGemInhibitor"]}],
          missing: ["SupportGemInhibitor"]
        )

      assert blocked?(issues)
      assert says?(issues, "Explosive Spear")
    end
  end

  test "Cannons, Ready! requires firing an attack projectile after placing the totem" do
    for v <- versions(), id <- [:eruption, :slams] do
      issues = check(v, :shockwave_totem, id, gear: %{"main1" => item(@mace)}, pins: ["37523"])
      assert blocked?(issues)
      assert says?(issues, "Cannons, Ready!")
    end
  end

  test "a converted fire spell still needs permission to deal chaos damage" do
    for v <- versions() do
      opts = [pins: ["42680"]]
      refute blocked?(check(v, :volcano, :channel, Keyword.put(opts, :gear, %{"main1" => item("unique:498")})))

      for gear <- [%{}, %{"main1" => item("unique:498")}] do
        assert blocked?(check(v, :volcano, :channel, pins: ["42680", "18684"], gear: gear))
        # Xoph's Blood has no verified attribute requirements. Its Avatar
        # of Fire must warn instead of claiming unconditional activation.
        issues = check(v, :volcano, :channel, opts ++ [gear: Map.put(gear, "amulet", item("unique:255"))])
        assert Keyword.has_key?(issues, :conditional)
        refute blocked?(issues)
      end

      assert blocked?(
               check(v, :volcano, :channel, opts ++ [links: [{"SkillGemVolcano", ["SupportGemBrutalityThree"]}]])
             )
    end
  end

  test "ten seconds between Viper Strikes can rule out the repeat without losing the opener" do
    for v <- versions() do
      opts = [
        gear: %{"main1" => measured_dagger(physical: {20, 32})},
        links: [{"SkillGemViperStrike", ["SupportGemHourglass"]}]
      ]

      stack = check(v, :viper, :stack, opts)
      assert blocked?(stack)
      assert says?(stack, "Hourglass")
      refute blocked?(check(v, :viper, :opening, opts))
    end
  end

  test "a Rhoa that cannot deal damage is not an unmounted attacker" do
    for v <- versions() do
      opts = [pins: ["41861"], links: [{"SkillGemRhoaMount", ["SupportGemBrutusBrain"]}]]
      issues = check(v, :companions, :rhoa, opts)
      assert says?(issues, "Brutus")
      assert blocked?(issues)
    end
  end

  test "a targe must grant Parry and Moonbeam needs usable damage" do
    for v <- versions() do
      hands = %{"off1" => item(@targe), "main1" => item(@spear)}
      refute blocked?(check(v, :twister, :riposte, gear: hands))
      bad = Map.put(hands, "main1", item("unique:336"))
      issues = check(v, :twister, :riposte, gear: bad)
      assert blocked?(issues)
      assert says?(issues, "Moonbeam")
      plain = "base:Metadata/Items/Armours/Shields/FourShieldStrDexUnique1VerisiumUnique1"
      assert blocked?(check(v, :twister, :riposte, gear: Map.put(hands, "off1", item(plain))))
    end
  end

  test "the cannon implicit disallows ammunition on both the base and Redemption" do
    for v <- versions(), id <- [:shot, :shatter], bow <- ["unique:442", @crossbow <> "4Endgame"] do
      issues = check(v, :fragmentation, id, gear: %{"main1" => item(bow)})
      assert blocked?(issues)
      assert says?(issues, "Ammunition")
    end
  end

  test "The Prisoner's Manacles prevent Pin and Freeze without preventing direct Shock" do
    for v <- versions() do
      opts = fn weapon -> [gear: %{"gloves" => item("unique:307"), "main1" => item(weapon)}] end
      refute blocked?(check(v, :falling_thunder, :power, opts.(@staff)))
      refute blocked?(check(v, :lightning_arrow, :thunder, opts.(@bow)))
      assert blocked?(check(v, :twister, :fire, opts.(@spear)))
      assert blocked?(check(v, :twister, :fire, opts.("unique:338")))
      assert blocked?(check(v, :fragmentation, :shatter, opts.(@crossbow)))
    end
  end

  defp weapon(id, type), do: Map.put(item(id), "damage", %{type => %{"min" => 5, "max" => 24}})

  test "a physical remainder after the skill conversion can supply a shifted ailment" do
    for v <- versions(),
        {topic, id, hand, pin} <- [
          {:lightning_arrow, :thunder, @bow, "6544"},
          {:fragmentation, :shatter, @crossbow, "58197"}
        ] do
      gear = %{"main1" => weapon(hand, "physical"), "helmet" => item("unique:76")}
      assert blocked?(check(v, topic, id, gear: gear))
      refute blocked?(check(v, topic, id, gear: gear, pins: [pin]))
    end
  end

  test "a conversion ring can remove or supply the required element, never silently when provisional" do
    for v <- versions(),
        {topic, variant, hand, element, ring, name} <- [
          {:lightning_arrow, :thunder, @bow, "physical", "unique:168", "Call of the Brotherhood"},
          {:falling_thunder, :power, @staff, "cold", "unique:165", "Whisper of the Brotherhood"},
          {:fragmentation, :shatter, @crossbow, "lightning", "unique:168", "Call of the Brotherhood"},
          {:fragmentation, :shatter, @crossbow, "physical", "unique:165", "Whisper of the Brotherhood"},
          {:lightning_arrow, :thunder, @bow, "physical", "unique:171", "Original Sin"}
        ] do
      gear = %{"main1" => weapon(hand, element), "ring1" => item(ring)}
      issues = check(v, topic, variant, gear: gear)
      refute blocked?(issues)
      assert Keyword.has_key?(issues, :conditional)
      assert says?(issues, name), inspect(issues)
      assert says?(issues, if(element == "physical", do: "removes", else: "supplies"))
    end
  end

  test "Storm Lord can Electrocute with lightning through The Three Dragons, unless immobilisation is blocked" do
    for v <- versions() do
      gear = %{"main1" => weapon(@bow, "physical"), "helmet" => item("unique:76")}
      options = fn gear -> check(v, :lightning_arrow, :thunder, gear: gear, pins: ["9029"]) end
      result = options.(gear)
      assert says?(result, "Electrocute")
      refute blocked?(result)
      assert blocked?(options.(Map.put(gear, "gloves", item("unique:307"))))
    end
  end

  test "Ward can supply physical damage for Pin on Whirling Slash" do
    for v <- versions() do
      opts = [
        gear: %{"main1" => weapon(@spear, "fire")},
        links: [{"SkillGemWhirlingSlash", ["SupportGemOlrothsHubris"]}]
      ]

      fire = check(v, :twister, :fire, opts)
      refute blocked?(fire)
      assert says?(fire, "Ward")
    end
  end

  test "Winter's Bite supplies cold and cannot by itself establish an ordinary poison hit" do
    for v <- versions() do
      gear = %{"main1" => item("unique:471")}
      warning = check(v, :viper, :opening, gear: gear)
      assert says?(warning, "physical or chaos")
      refute blocked?(warning)

      for opts <- [
            [gear: Map.put(gear, "off1", measured_dagger(physical: {10, 14}))],
            [gear: Map.put(gear, "gloves", item("unique:97"))],
            [gear: gear, links: [{"SkillGemViperStrike", ["SupportGemChaosInfusion"]}]]
          ] do
        refute says?(check(v, :viper, :opening, opts), "physical or chaos")
      end
    end
  end

  test "unverified equipment can change an ailment without ruling out a known source" do
    for v <- versions(),
        {topic, variant, hand} <- [{:lightning_arrow, :thunder, @bow}, {:fragmentation, :shatter, @crossbow}] do
      weapon = weapon(hand, "physical")
      gear = %{"main1" => weapon, "amulet" => item("unique:255")}
      issues = check(v, topic, variant, gear: gear)
      refute blocked?(issues), inspect(issues)
      assert Keyword.has_key?(issues, :conditional)
      assert blocked?(check(v, topic, variant, gear: gear, pins: ["18684"]))

      shifted = %{"main1" => weapon, "helmet" => item("unique:76")}
      issues = check(v, topic, variant, gear: shifted, uncertain: true)
      refute blocked?(issues), inspect(issues)
      assert says?(issues, "Three Dragons")
      assert blocked?(check(v, topic, variant, gear: shifted))
    end
  end

  test "provisional restrictions on Immobilisation cannot unconditionally block Pin, Freeze or Electrocute" do
    for v <- versions(),
        {topic, variant, hand, pins} <- [
          {:twister, :fire, @spear, []},
          {:fragmentation, :shatter, @crossbow, []},
          {:lightning_arrow, :thunder, @bow, ["9029"]}
        ] do
      gear = %{"main1" => weapon(hand, "physical"), "gloves" => item("unique:307")}
      issues = check(v, topic, variant, gear: gear, pins: pins, uncertain: true)
      refute blocked?(issues), inspect(issues)
      assert says?(issues, "Manacles")
      assert blocked?(check(v, topic, variant, gear: gear, pins: pins))
    end
  end

  test "two optional conversion rings cannot supply lightning from a fire hit" do
    for v <- versions() do
      for rings <- [["unique:168", "unique:165"], ["unique:165", "unique:165"]] do
        [first, second] = rings
        gear = %{"main1" => weapon(@bow, "fire"), "ring1" => item(first), "ring2" => item(second)}
        assert blocked?(check(v, :lightning_arrow, :thunder, gear: gear))
        cold = Map.put(gear, "main1", weapon(@bow, "cold"))
        issues = check(v, :lightning_arrow, :thunder, gear: cold)
        refute blocked?(issues), inspect(issues)
        assert says?(issues, "Whisper of the Brotherhood")
      end
    end
  end

  test "Expanse postpones Viper Strike and Tempest Flurry even without Hourglass" do
    for v <- versions(),
        {topic, variant, gem, weapon} <- [
          {:viper, :stack, "SkillGemViperStrike", measured_dagger(physical: {20, 32})},
          {:falling_thunder, :power, "SkillGemTempestFlurry", item(@staff)}
        ] do
      issues = check(v, topic, variant, gear: %{"main1" => weapon}, links: [{gem, ["SupportGemExpanse"]}])
      assert blocked?(issues), inspect(issues)
      assert says?(issues, "Expanse")
    end
  end

  test "two stocked uses can apply a second poison before cooldown recovery" do
    for v <- versions(), support <- ~w(SupportGemHourglass SupportGemExpanse) do
      opts = [
        gear: %{"main1" => measured_dagger(physical: {20, 32})},
        links: [{"SkillGemViperStrike", [support, "SupportGemSecondWind"]}]
      ]

      issues = check(v, :viper, :stack, opts)
      refute blocked?(issues), inspect(issues)
      assert says?(issues, "Second Wind")
    end
  end

  test "Moonbeam can convert to chaos after its own cold conversion" do
    for v <- versions() do
      gear = %{"main1" => item("unique:336"), "off1" => item(@targe), "ring1" => item("unique:171")}
      issues = check(v, :twister, :riposte, gear: gear)
      refute blocked?(issues), inspect(issues)
      assert says?(issues, "Original Sin")
    end
  end

  test "a converted hit can still trigger a rod, a stance or a nova without inflicting an ailment" do
    sword = "base:Metadata/Items/Weapons/OneHandWeapons/OneHandSwords/FourOneHandSword1"

    for v <- versions(),
        {topic, variant, gear} <- [
          {:lightning_arrow, :rod, %{"main1" => weapon(@bow, "physical")}},
          {:falling_thunder, :slam, %{"main1" => weapon(@staff, "physical")}},
          {:charged_slash, :ready, %{"main1" => weapon(sword, "physical")}},
          {:ice_nova, :frostbolt, %{}}
        ] do
      issues = check(v, topic, variant, gear: gear, pins: ["18684"])
      refute blocked?(issues), inspect(issues)
      assert says?(issues, "Avatar of Fire")
    end
  end

  test "Avatar of Fire enables Three Dragons' fire source while keeping ordinary Shock and Freeze unavailable" do
    for v <- versions(),
        {topic, variant, hand} <- [
          {:lightning_arrow, :thunder, @bow},
          {:falling_thunder, :power, @staff}
        ] do
      gear = %{"main1" => weapon(hand, "physical")}
      assert blocked?(check(v, topic, variant, gear: gear, pins: ["18684"]))
      helmet = Map.put(gear, "helmet", item("unique:76"))
      result = check(v, topic, variant, gear: helmet, pins: ["18684"])
      refute blocked?(result), inspect(result)
      assert says?(result, "Three Dragons")
      assert says?(result, "fire damage")
      freeze = Map.put(helmet, "main1", weapon(@crossbow, "physical"))
      assert blocked?(check(v, :fragmentation, :shatter, gear: freeze, pins: ["18684"]))
    end
  end

  test "Avatar of Fire and Pure Brutality cannot supply the hit that the sequence promises" do
    for v <- versions(),
        {topic, variant, main, skill} <- [
          {:fragmentation, :shot, @crossbow, "SkillGemFragmentationRounds"},
          {:twister, :close, @spear, "SkillGemTwister"},
          {:twister, :ranged, @spear, "SkillGemTwister"},
          {:shockwave_totem, :slams, @mace, "SkillGemShockwaveTotem"}
        ] do
      opts = [gear: %{"main1" => weapon(main, "physical")}, links: [{skill, ["SupportGemBrutalityThree"]}]]
      ordinary = check(v, topic, variant, opts)
      refute blocked?(ordinary), inspect(ordinary)
      blocked = check(v, topic, variant, [pins: ["18684"]] ++ opts)
      assert blocked?(blocked), inspect({variant, blocked})
      assert says?(blocked, "Pure Brutality")
      provisional = check(v, topic, variant, put_in(opts, [:gear, "amulet"], item("unique:255")))
      refute blocked?(provisional)
      assert says?(provisional, "Avatar of Fire")
    end
  end

  test "an unverified Avatar of Fire warns on chaos damage, prohibited elemental damage and physical Pin" do
    for v <- versions(),
        {topic, variant, gear} <- [
          {:essence_drain, :drain, %{}},
          {:twister, :close, %{"main1" => item("unique:336")}},
          {:twister, :fire, %{"main1" => weapon(@spear, "physical")}}
        ] do
      issues = check(v, topic, variant, gear: Map.put(gear, "amulet", item("unique:255")))
      refute blocked?(issues), inspect({variant, issues})

      assert Enum.any?(issues, fn {kind, message} -> kind == :conditional and message =~ "Avatar of Fire" end),
             inspect({variant, issues})
    end
  end

  test "a provisional conversion does not cancel the Electrocution required by The Storm Lord" do
    for v <- versions() do
      gear = %{"main1" => weapon(@bow, "physical"), "ring1" => item("unique:168")}
      options = fn gear -> check(v, :lightning_arrow, :thunder, gear: gear, pins: ["9029"]) end
      blocked = options.(Map.put(gear, "gloves", item("unique:307")))
      assert blocked?(blocked), inspect(blocked)
      assert says?(blocked, "Manacles")
      possible = options.(gear)
      refute blocked?(possible), inspect(possible)
      assert says?(possible, "Electrocute")
      assert says?(possible, "Call of the Brotherhood")
    end
  end

  test "a fire source can come from the weapon, a provisional amulet, or the passive independently" do
    for v <- versions() do
      gear = %{"main1" => item("unique:470")}
      refute blocked?(check(v, :lightning_arrow, :rod, gear: gear))
      assert blocked?(check(v, :lightning_arrow, :thunder, gear: gear))
      helmet = Map.put(gear, "helmet", item("unique:76"))
      refute blocked?(check(v, :lightning_arrow, :thunder, gear: helmet))
      amulet = Map.merge(helmet, %{"main1" => weapon(@bow, "physical"), "amulet" => item("unique:255")})
      conditional = check(v, :lightning_arrow, :thunder, gear: amulet)
      refute blocked?(conditional)
      assert says?(conditional, "Xoph")
      pinned = check(v, :lightning_arrow, :thunder, gear: amulet, pins: ["18684"])
      refute blocked?(pinned)
      refute says?(pinned, "Xoph")
    end
  end

  test "the Manacles' requirement multiplier needs its own verified item line" do
    for v <- versions() do
      {:ok, gear} = Gear.fetch(Gear.latest()[Gems.patch(v.version)])
      {:ok, gloves} = Calculations.Equipment.describe(gear, "unique:307")
      assert %{str: 64, dex: 0, int: 64, level: 45} = gloves.requirements

      changed =
        update_in(gear, ["uniques", "307", "effects"], &List.delete(&1, "100% increased Attribute Requirements"))

      {:ok, gloves} = Calculations.Equipment.describe(changed, "unique:307")
      refute :no_immobilise in gloves.flags
      assert %{str: 32, dex: 0, int: 32, level: 45} = gloves.requirements
    end
  end

  test "new combos check the real producer and restrictions on the actual projectile" do
    for v <- versions() do
      refute blocked?(check(v, :dark_effigy, :debuff, []))

      for key <- ["59451", "18684"] do
        assert blocked?(check(v, :dark_effigy, :debuff, pins: [key]))
      end

      gear = %{"main1" => weapon(@bow, "physical")}
      refute blocked?(check(v, :flame_wall, :arrows, gear: gear))

      blocked =
        check(v, :flame_wall, :arrows,
          gear: gear,
          links: [{"SkillGemLightningArrow", ["SupportGemBrutalityThree"]}]
        )

      assert blocked?(blocked)
      assert says?(blocked, "Pure Brutality")
      assert says?(check(v, :volcano, :staff_slam, gear: %{"main1" => item(@staff)}), "overlap")
    end
  end

  test "Volcano can still hit with a verified gain when the weapon prevents elemental damage" do
    for v <- versions() do
      gear = %{"main1" => item("unique:498"), "ring1" => item("unique:169", %{"extra_chaos" => 35})}
      refute blocked?(check(v, :volcano, :channel, gear: gear))
      assert blocked?(check(v, :volcano, :channel, gear: Map.delete(gear, "ring1")))

      for link <- ["SupportGemEmbitter", "SupportGemBrutalityThree"] do
        assert blocked?(check(v, :volcano, :channel, gear: gear, links: [{"SkillGemVolcano", [link]}]))
      end
    end
  end

  test "Ice Nova can release a surviving hit even when its cold base is blocked" do
    for v <- versions() do
      gear = %{"main1" => item("unique:336"), "ring1" => item("unique:169", %{"extra_chaos" => 35})}
      refute blocked?(check(v, :ice_nova, :frostbolt, gear: gear))
      assert blocked?(check(v, :ice_nova, :frostbolt, gear: Map.delete(gear, "ring1")))

      for link <- ["SupportGemEmbitter", "SupportGemBrutalityThree"] do
        assert blocked?(check(v, :ice_nova, :frostbolt, gear: gear, links: [{"SkillGemIceNova", [link]}]))
      end
    end
  end
end
