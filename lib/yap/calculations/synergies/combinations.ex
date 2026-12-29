defmodule Yap.Calculations.Synergies.Combinations do
  @moduledoc """
  Additional reviewed sequences. Each has a usable version that doesn't
  depend on the trigger. Class and Ascendancy are discovery hints only.
  """
  import Yap.Calculations.Synergies.Sequence, only: [build: 5, step: 3, step: 4]

  @groups [
    {:lightning_arrow, "Lightning Arrow", "SkillGemLightningArrow", "Ranger", "Ranger1"},
    {:fragmentation, "Fragmentation Rounds", "SkillGemFragmentationRounds", "Mercenary", "Mercenary1"},
    {:essence_drain, "Essence Drain", "SkillGemEssenceDrain", "Witch", "Witch3"},
    {:ice_nova, "Ice Nova", "SkillGemIceNova", "Sorceress", "Sorceress1"},
    {:shockwave_totem, "Shockwave Totem", "SkillGemShockwaveTotem", "Warrior", "Warrior2"},
    {:volcano, "Volcano", "SkillGemVolcano", "Druid", "Druid1"},
    {:falling_thunder, "Falling Thunder", "SkillGemFallingThunder", "Monk", "Monk1"},
    {:charged_slash, "Charged Slash", "SkillGemChargedSlash", "Duelist", "Duelist2"},
    {:cross_slash, "Cross Slash", "SkillGemWolfCrossSlash", "Druid", "Druid2"},
    {:dark_effigy, "Dark Effigy", "SkillGemDarkEffigy", "Witch", "Witch3"},
    {:flame_wall, "Flame Wall", "SkillGemFlameWall", "Sorceress", "Sorceress2"}
  ]

  def topics, do: for({key, label, gem, _, _} <- @groups, do: {key, label, gem})

  def suggested(class) do
    case List.keyfind(@groups, class, 3) do
      {topic, _, _, _, branch} -> {topic, branch}
      nil -> nil
    end
  end

  def list(:lightning_arrow, _) do
    rod =
      step(
        "SkillGemLightningRod",
        :rod,
        "Plant a rod near the target. An incoming beam charges the rod for another burst.",
        suggestions: [{"SupportGemPrimalArmament", "20% more elemental damage for the rod’s bursts."}]
      )

    arrow =
      step(
        "SkillGemLightningArrow",
        :burst,
        "Hit an enemy or wall close enough for a beam to chain to the rod. Lightning Arrow shortens the burst delay.",
        needs: [:rod]
      )

    herald =
      step(
        "SkillGemHeraldOfThunder",
        :herald,
        "Activate before combat. The Herald’s bolts cannot supply the initial Shock."
      )

    [
      build(:rod, "Chain to a rod", :burst, [rod, arrow], buttons: 2, fallback: :arrow, checks: [:lightning, :reach]),
      build(
        :thunder,
        "Herald on kill",
        :bolts,
        [
          herald,
          rod,
          %{
            arrow
            | gives: [:bolts],
              needs: [:herald, :rod, :kill_near_pack],
              instruction:
                "Chain to the rod and Shock a target with Lightning Arrow. Kill that Shocked enemy with a non-Herald attack hit. Your following attack hits release bolts.",
              suggestions: [
                {"SupportGemConduction", "100% more chance to Shock with Lightning Arrow. A Shock still has to land."}
              ]
          }
        ],
        buttons: 2,
        fallback: :rod,
        checks: [:lightning, :reach, :herald_shock, :kill]
      ),
      build(
        :arrow,
        "Arrow alone",
        :beam,
        [
          step(
            "SkillGemLightningArrow",
            :beam,
            "Aim at an enemy or wall. Beams chain to nearby targets without needing a rod.",
            suggestions: [{"SupportGemPrimalArmament", "20% more elemental attack damage for your arrow."}]
          )
        ],
        buttons: 1,
        checks: [:lightning]
      )
    ]
  end

  def list(:fragmentation, _) do
    fire =
      step(
        "SkillGemFragmentationRounds",
        :fragments,
        "Load Fragmentation Rounds and fire your crossbow. These rounds cannot inflict their own Freeze.",
        suggestions: [{"SupportGemNimbleReload", "60% increased reload speed helps you reload between volleys."}]
      )

    [
      build(
        :shatter,
        "Explode a Freeze",
        :shrapnel,
        [
          step(
            "SkillGemPermafrostBolts",
            :frozen,
            "Load Permafrost Bolts and fire your crossbow until the target is Frozen. Chill alone is insufficient.",
            suggestions: [{"SupportGemGlaciation", "50% more Freeze buildup helps reach the threshold."}]
          ),
          %{
            fire
            | gives: [:shrapnel],
              spends: [:frozen],
              instruction:
                "Load Fragmentation Rounds and fire before the target thaws. The explosion consumes Freeze. Freeze again for another explosion."
          }
        ],
        buttons: 3,
        fallback: :shot,
        checks: [:freeze]
      ),
      build(:shot, "Direct bolts", :fragments, [fire], buttons: 2, checks: [:weapon_hit])
    ]
  end

  def list(:essence_drain, situation) do
    support =
      case situation do
        :packs -> {"SupportGemPersistence", "30% more duration gives the debuff time to spread before it expires."}
        :boss -> {"SupportGemSwiftAffliction", "30% more damage over time with 20% less duration. Refresh more often."}
      end

    drain =
      step("SkillGemEssenceDrain", :dot, "Hit the target and refresh the chaos debuff before it expires.",
        suggestions: [support]
      )

    [
      build(
        :contagion,
        "Spread chaos debuffs",
        :spread,
        [
          step("SkillGemContagion", :infected, "Infect one enemy near the rest of the pack.",
            suggestions: [{"SupportGemMagnifiedEffect", "35% increased area helps reach nearby enemies."}]
          ),
          %{
            drain
            | gives: [:spread],
              needs: [:infected, :kill_near_pack],
              instruction:
                "Hit that same enemy. Kill it while both debuffs are active. Contagion spreads the chaos debuff to all nearby targets. Poison has a separate target limit."
          }
        ],
        buttons: 2,
        fallback: :drain,
        checks: [:chaos_dot, :kill]
      ),
      build(:drain, "Single target", :dot, [drain], buttons: 1, checks: [:chaos_dot])
    ]
  end

  def list(:ice_nova, situation) do
    support =
      case situation do
        :packs -> {"SupportGemMagnifiedEffect", "35% increased area covers more enemies around the origin."}
        :boss -> {"SupportGemArcaneTempo", "15% increased cast speed helps time the nova."}
      end

    nova =
      step("SkillGemIceNova", :nova, "Cast away from any Frostbolt to centre the wave on yourself.",
        suggestions: [support]
      )

    [
      build(
        :frostbolt,
        "Cast on a Frostbolt",
        :remote,
        [
          step("SkillGemFrostbolt", :travelling, "Send the bolt towards the target. It explodes on terrain."),
          %{
            nova
            | gives: [:remote],
              needs: [:travelling],
              instruction: "Aim near the travelling bolt to centre the wave on it. This works without Freeze."
          }
        ],
        buttons: 2,
        fallback: :nova,
        checks: [:cold, :aim]
      ),
      build(:nova, "Around you", :nova, [nova], buttons: 1, checks: [:cold, :self_nova])
    ]
  end

  def list(:shockwave_totem, _) do
    totem =
      step(
        "SkillGemShockwaveTotem",
        :slams,
        "Place the totem next to the target for repeated slams. It cannot create Jagged Ground.",
        suggestions: [
          {"SupportGemPersistence",
           "30% more totem duration keeps it attacking longer. Earthquake’s timer is unchanged."}
        ]
      )

    [
      build(
        :eruption,
        "Erupt Jagged Ground",
        :eruption,
        [
          step(
            "SkillGemEarthquake",
            :ground,
            "Use a mace to leave a patch of Jagged Ground. Check the patch limit first."
          ),
          %{
            totem
            | gives: [:eruption],
              spends: [:ground],
              instruction:
                "Place the totem so a slam hits the patch before it detonates. Create a fresh patch for the next eruption."
          }
        ],
        buttons: 2,
        fallback: :slams,
        checks: [:totem, :aftershock, :weapon_hit]
      ),
      build(:slams, "Repeated slams", :slams, [totem], buttons: 1, checks: [:totem, :weapon_hit])
    ]
  end

  def list(:volcano, _) do
    volcano =
      step(
        "SkillGemVolcano",
        :volcano,
        "Channel and release the volcano. Extra stages strengthen its first eruption only.",
        suggestions: [{"SupportGemPersistence", "30% more duration keeps the volcano active longer."}]
      )

    [
      build(
        :magma,
        "Trigger with Rolling Magma",
        :spray,
        [
          volcano,
          step(
            "SkillGemRollingMagma",
            :spray,
            "With a talisman, become a Wyvern. Land a bounce on the active volcano. This impact counts as a slam and triggers another spray.",
            needs: [:volcano],
            suggestions: [
              {"SupportGemPrimalArmament",
               "20% more elemental damage for Rolling Magma. The volcano is a separate spell."}
            ]
          )
        ],
        buttons: 2,
        fallback: :channel,
        checks: [:volcanic, :impact]
      ),
      build(:channel, "Channel the eruption", :volcano, [volcano], buttons: 1, checks: [:volcanic]),
      slam(
        volcano,
        :bear,
        "Furious Slam",
        "SkillGemFuriousSlam",
        "Become a Bear with a talisman and slam the active volcano."
      ),
      slam(
        volcano,
        :staff_slam,
        "Falling Thunder",
        "SkillGemFallingThunder",
        "Slam the active volcano with your quarterstaff. The melee slam works without a Power Charge."
      )
    ]
  end

  def list(:cross_slash, _) do
    [
      build(
        :predator,
        "Activate Predator’s Mark",
        :shockwave,
        [
          step(
            "SkillGemWolfPounce",
            :marked,
            "Pounce on the target. With no other Mark socketed, the highest rarity enemy hit gets Predator’s Mark."
          ),
          step(
            "SkillGemWolfCrossSlash",
            :shockwave,
            "Aim both gouges at that marked enemy to activate the Mark and create an extra shockwave.",
            spends: [:marked],
            suggestions: [{"SupportGemMagnifiedEffect", "35% increased area of effect for the two gouges."}]
          )
        ],
        buttons: 2,
        checks: [:weapon_hit, :marked]
      )
    ]
  end

  def list(:dark_effigy, _) do
    [
      build(
        :debuff,
        "Target Essence Drain",
        :bombard,
        [
          step(
            "SkillGemEssenceDrain",
            :dot,
            "Hit the target with Essence Drain to inflict a chaos damage over time debuff."
          ),
          step(
            "SkillGemDarkEffigy",
            :bombard,
            "Place the totem in range. Refresh Essence Drain before the debuff expires.",
            needs: [:dot],
            suggestions: [{"SupportGemPersistence", "30% more duration keeps the totem active longer."}]
          )
        ],
        buttons: 2,
        checks: [:chaos_dot, :totem]
      )
    ]
  end

  def list(:flame_wall, _) do
    for {id, label, gem, shot} <- [
          {:knives, "Ethereal Knives", "SkillGemEtherealKnives",
           "Throw knives through the wall from outside Stealth. Spectral knives cannot hit the target."},
          {:arrows, "Lightning Arrow", "SkillGemLightningArrow",
           "Fire an arrow through the wall. Keep the enemy on the far side."},
          {:bolts, "Permafrost Bolts", "SkillGemPermafrostBolts",
           "Load Permafrost Bolts, then fire through the wall. Allow time to reload."}
        ] do
      build(
        id,
        "Shoot through with #{label}",
        :enhanced,
        [
          step("SkillGemFlameWall", :wall, "Place the wall between you and the enemy.",
            suggestions: [{"SupportGemPersistence", "30% more duration gives you more time to shoot through the wall."}]
          ),
          step(gem, :enhanced, shot, needs: [:wall])
        ],
        buttons: 2,
        checks: [:wall]
      )
    end
  end

  def list(:falling_thunder, _) do
    [
      build(
        :power,
        "Spend a Power Charge",
        :projectiles,
        [
          step(
            "SkillGemTempestFlurry",
            :shocked,
            "Use Tempest Flurry four times in quick succession for the final lightning hit. Check the target is Shocked before moving on.",
            suggestions: [
              {"SupportGemConduction",
               "100% more chance to Shock with Tempest Flurry. Siphoning Strike cannot supply the first Shock."}
            ]
          ),
          step(
            "SkillGemSiphoningStrike",
            :power,
            "Strike the same enemy while Shocked. Consuming the Shock grants a Power Charge.",
            spends: [:shocked]
          ),
          step(
            "SkillGemFallingThunder",
            :projectiles,
            "Spend the Power Charge to fire lightning projectiles from the slam. Build another charge before repeating.",
            spends: [:power],
            suggestions: [
              {"SupportGemPerpetualCharge",
               "25% chance to keep a charge. The first charge still has to come from a Shock."}
            ]
          )
        ],
        buttons: 3,
        fallback: :slam,
        checks: [:lightning, :flurry_shock, :power]
      ),
      build(
        :slam,
        "Slam without charges",
        :slam,
        [
          step(
            "SkillGemFallingThunder",
            :slam,
            "Hit the cone in front of you. Without a Power Charge the slam fires no projectiles.",
            suggestions: [{"SupportGemMartialTempo", "15% increased attack speed for repeated slams."}]
          )
        ],
        buttons: 1,
        checks: [:lightning]
      )
    ]
  end

  def list(:charged_slash, _) do
    [
      build(
        :ready,
        "Ready Stance",
        :spin,
        [
          step(
            "SkillGemBloodiedBlade",
            :ready,
            "Keep holding after the attack to enter Ready Stance. Spending a Frenzy Charge or consuming Parried gives Blood Stance, which also works."
          ),
          step(
            "SkillGemChargedSlash",
            :spin,
            "Attack from Ready Stance to spin and release chaining projectiles. This version cannot Shock.",
            spends: [:ready],
            suggestions: [{"SupportGemPrimalArmament", "20% more elemental attack damage without relying on Shock."}]
          )
        ],
        buttons: 2,
        fallback: :slash,
        checks: [:lightning, :ready_stance]
      ),
      build(
        :slash,
        "Standing slash",
        :slash,
        [
          step(
            "SkillGemChargedSlash",
            :slash,
            "Strike from outside Ready Stance for a frontal slash instead of spinning.",
            suggestions: [{"SupportGemMartialTempo", "15% increased attack speed for repeated sword strikes."}]
          )
        ],
        buttons: 1,
        checks: [:lightning]
      )
    ]
  end

  def list(_, _), do: []

  defp slam(volcano, id, label, gem, instruction) do
    build(
      id,
      "Trigger with #{label}",
      :spray,
      [
        volcano,
        step(gem, :spray, instruction, needs: [:volcano])
      ],
      buttons: 2,
      fallback: :channel,
      checks: [:volcanic, :slam_overlap]
    )
  end
end
