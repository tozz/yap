defmodule Yap.Calculations.Synergies.Recipes do
  @moduledoc """
  Reviewed skills, events and support packages. Recommendations are tied
  to effects and situations, never to the class that first suggested them.
  """
  import Yap.Calculations.Synergies.Sequence, only: [build: 5, step: 3, step: 4]
  alias Yap.Calculations.Synergies.{Combinations, Evidence, Links, Sequence}

  @topics [
            {:twister, "Twister", "SkillGemTwister"},
            {:viper, "Viper Strike", "SkillGemViperStrike"},
            {:blades, "Whirling Blades", "SkillGemWhirlingBlades"},
            {:companions, "Wolf Pack and companions", "SkillGemWolfPack"}
          ] ++ Combinations.topics()
  @scenarios [packs: "Packs", boss: "Boss without adds"]

  def topics, do: @topics

  def companion_attack, do: {"SkillGemLightningSpear", ["SupportGemLightningInfusion"]}

  # A support suggestion can be skipped. Losing an action or a required
  # link instead invalidates that entire sequence, including its suggestions.
  def suggested_keys(verified \\ MapSet.new(Evidence.keys()), alternatives \\ %{}) do
    {skill, links} = companion_attack()
    attack = if skill in verified, do: [skill | links], else: []

    for {topic, _, _} <- topics(),
        {scenario, _} <- scenarios(),
        recipe <- list(topic, scenario),
        option <- variants(recipe, alternatives),
        Enum.all?(option.steps, fn step ->
          step.skill in verified and Enum.all?(step.links, fn {id, _} -> id in verified end)
        end),
        key <- Sequence.keys(option),
        key in verified,
        into: MapSet.intersection(MapSet.new(attack), verified),
        do: key
  end

  defp variants(%{id: :eclipse} = recipe, %{fortune: true}), do: [recipe, fortune(recipe)]

  defp variants(%{id: :fire} = recipe, %{all_hits_pin: 1} = effects) do
    [recipe, %{recipe | steps: Links.adapt(recipe.steps, effects)}]
  end

  defp variants(recipe, _), do: [recipe]

  def scenarios, do: @scenarios
  def parse(key), do: Enum.find_value(@topics, fn {id, _, _} -> if key == to_string(id), do: id end)
  def main(topic), do: elem(List.keyfind(@topics, topic, 0), 2)
  def label(topic), do: elem(List.keyfind(@topics, topic, 0), 1)

  def get(topic, scenario, id), do: Enum.find(list(topic, scenario), &(&1.id == id))

  # Resolve the source before socket checks. One Eclipse skill can be
  # supplied by either the reserved buff or a verified Ascendancy passive.
  def fortune(%{id: :eclipse, steps: [_, eclipse, blades]} = recipe) do
    charge = %{
      eclipse
      | needs: [],
        instruction: "Dark Fortune regenerates Darkness. Build 100 Glory before activating Eclipse."
    }

    %{recipe | title: "Eclipse with Dark Fortune", steps: [charge, blades], checks: [:weapon_hit, :fortune]}
  end

  def needs_fortune?(effects) do
    Map.get(effects, :no_spirit, 0) > 0 or Map.get(effects, :no_critical_hits, 0) > 0
  end

  # Look for a main skill first, then for an existing setup skill.
  # A separate weapon set must never choose the default for this one.
  def matching(ids) do
    mains = for id <- ids, {topic, _, ^id} <- @topics, do: topic

    producers =
      for {topic, _, _} <- @topics,
          topic not in mains,
          Enum.any?(list(topic, :packs), fn recipe -> Enum.any?(recipe.steps, &(&1.skill in ids)) end),
          do: topic

    mains ++ producers
  end

  def default(rows, set, class) do
    ids = for row <- Yap.Calculations.Synergies.Links.active(rows, set), do: row["id"]
    List.first(matching(ids)) || starting(class)
  end

  defp starting("Shadow"), do: :viper

  defp starting(class) do
    case Combinations.suggested(class) do
      {topic, _} -> topic
      nil -> :twister
    end
  end

  def list(:blades, _) do
    supports = [{"SupportGemMartialTempo", "15% increased attack speed. Each volley still needs a target in reach."}]
    blades = "Throw knives with a dagger. Multiple knives can hit one target. Only count the ones that connect."

    [
      build(
        :ambush,
        "From Stealth",
        :ambush,
        [
          step(
            "SkillGemShroud",
            :stealth,
            "Dash into Stealth before the attack. Wait for Shroud to recover between uses."
          ),
          step("SkillGemWhirlingBlades", :ambush, blades <> " Ambushing spends Darkness for extra knives.",
            spends: [:stealth],
            suggestions: supports
          )
        ],
        buttons: 2,
        checks: [:weapon_hit]
      ),
      build(
        :eclipse,
        "Charge Eclipse",
        :volley,
        [
          step(
            "SkillGemGrimBargain",
            :bargain,
            "Keep Grim Bargain active. Land critical hits with ordinary attacks to regenerate Darkness."
          ),
          step("SkillGemEclipse", :eclipse, "Gain Darkness to build Glory. Activate Eclipse when full.",
            needs: [:bargain]
          ),
          step(
            "SkillGemWhirlingBlades",
            :volley,
            blades <>
              " During Eclipse every attack counts as coming from Stealth. Return to ordinary attacks when it runs out.",
            needs: [:eclipse],
            suggestions: supports
          )
        ],
        buttons: 2,
        fallback: :ambush,
        checks: [:weapon_hit, :darkness]
      )
    ]
  end

  def list(:twister, situation) do
    slash = step("SkillGemWhirlingSlash", :whirlwind, "Stay inside the Whirlwind. Leaving collapses it.")

    finish =
      "Send Twister through the Whirlwind. It consumes the storm and creates extra twisters with 80% more damage per stage."

    supports = twister_supports(situation)

    [
      build(
        :close,
        "Close range",
        :extra_twisters,
        [
          slash,
          step("SkillGemTwister", :extra_twisters, finish, spends: [:whirlwind], suggestions: supports)
        ],
        buttons: 2,
        checks: [:weapon_hit]
      ),
      build(
        :ranged,
        "From a distance",
        :extra_twisters,
        [
          step(
            "SkillGemWhirlwindLance",
            :whirlwind,
            "Land the spear ahead of you. Stay outside the Whirlwind or it collapses."
          ),
          step("SkillGemTwister", :extra_twisters, finish, spends: [:whirlwind], suggestions: supports)
        ],
        buttons: 2,
        fallback: :close,
        checks: [:weapon_hit]
      ),
      build(
        :fire,
        "Ignited Ground",
        :fire_twisters,
        [
          step("SkillGemCombatFrenzy", :ready, "Activate before attacking. Wait for its charge interval to reset."),
          step(
            "SkillGemWhirlingSlash",
            [:whirlwind, :frenzy],
            "Stay inside your Whirlwind. Keep hitting until a Pin grants a Frenzy Charge.",
            needs: [:ready],
            links: [{"SupportGemPin", "Physical hits build Pin instead of Stun. One hit may fall short."}]
          ),
          step(
            "SkillGemExplosiveSpear",
            :ignited_ground,
            "Spend the charge to explode immediately and create Ignited Ground in Twister’s path.",
            spends: [:frenzy],
            suggestions: [{"SupportGemPerpetualCharge", "25% chance to keep a charge. You still need the first one."}]
          ),
          step(
            "SkillGemTwister",
            :fire_twisters,
            "Consume the Whirlwind and cross the fire before it fades. Twister gains 50% as fire damage. Added fire on a weapon cannot create this surface.",
            spends: [:whirlwind],
            needs: [:ignited_ground],
            suggestions:
              supports ++
                [
                  {"SupportGemCatalysingElements",
                   "Triggers a discharge when allied elemental ground empowers Twister."}
                ]
          )
        ],
        buttons: 3,
        fallback: :close,
        checks: [:pin, :spend_frenzy, :fire]
      ),
      build(
        :riposte,
        "After a parry",
        :moonbeams,
        [
          slash,
          step(
            "SkillGemTwister",
            :moonbeams,
            "Hit a Parried enemy while consuming your Whirlwind. Generating a Frenzy Charge with this hit primes Moonbeams for your next attack.",
            spends: [:whirlwind, :parried],
            links: [
              {"SupportGemRetort", "Consumes Parried on hit for a Frenzy Charge."},
              {"SupportGemLunarBombardment",
               "Requires this skill to generate Frenzy. An Endurance Charge cannot trigger it."}
            ]
          )
        ],
        buttons: 3,
        fallback: :close,
        checks: [:parry]
      )
    ]
  end

  def list(:viper, situation) do
    opening =
      step("SkillGemViperStrike", :poison, "Hit with a dagger to apply Poison.",
        suggestions: [{"SupportGemDeadlyPoisonTwo", "100% more Poison effect at the cost of 30% less hit damage."}]
      )

    [
      build(:opening, "Opening poison", :poison, [opening], buttons: 1, checks: [:poison]),
      build(
        :stack,
        "Stack poisons",
        :stacked,
        [
          %{
            opening
            | gives: [:stacked],
              instruction: "Strike again before the first ordinary poison expires.",
              links: [{"SupportGemComorbidity", "Room for one more ordinary poison, with 20% less Poison duration."}]
          }
        ],
        buttons: 1,
        fallback: :opening,
        checks: [:poison, :ordinary, :stack]
      ),
      build(
        :spread,
        "Spread on kill",
        :spread,
        [
          step("SkillGemHeraldOfPlague", :herald, "Keep the Herald active. Its spread deals no separate hit damage."),
          %{
            opening
            | gives: [:spread],
              needs: [:herald, :kill_near_pack],
              instruction: "Poison a target and kill it near other enemies while the poison is active."
          }
        ],
        buttons: 1,
        fallback: :opening,
        checks: [:poison, :kill]
      ),
      build(
        :bite,
        "Convert poison",
        :necrotic,
        [
          opening,
          step(
            "SkillGemVipersBite",
            :necrotic,
            "Stab the same target before expiry. All regular Poison becomes Necrotic and its duration refreshes.",
            spends: [:poison]
          )
        ],
        buttons: 2,
        fallback: :opening,
        checks: [:poison, :ordinary, :bite]
      )
    ]
    |> prioritize_packs(situation)
  end

  def list(:companions, situation) do
    wolves =
      step("SkillGemWolfPack", :pack, "Activate Wolf Pack. The wolves count as one companion type.",
        suggestions: wolf_supports(situation)
      )

    beast =
      step(
        "SkillGemTameBeast",
        :pair,
        "Capture a rare Beast by killing it while engulfed in wisps. Summon it alongside your wolves.",
        needs: [:pack]
      )

    rhoa =
      step(
        "SkillGemRhoaMount",
        :trio,
        "Summon the Rhoa as a third type. It can fight unmounted. Riding requires a bow or spear.",
        needs: [:pair]
      )

    [
      build(:wolves, "Wolf Pack", :pack, [wolves], buttons: 0),
      build(:pair, "Add a captured Beast", :pair, [wolves, beast], buttons: 0, fallback: :wolves, checks: [:capture]),
      build(
        :rhoa,
        "Add a Rhoa",
        :mounted_pair,
        [
          wolves,
          %{
            rhoa
            | gives: [:mounted_pair],
              needs: [:pack],
              instruction:
                "Summon the Rhoa alongside your wolves. It can fight unmounted. Riding requires a bow or spear."
          }
        ],
        buttons: 0,
        fallback: :wolves
      ),
      build(:trio, "Add a Beast and Rhoa", :trio, [wolves, beast, rhoa],
        buttons: 0,
        fallback: :pair,
        checks: [:capture]
      )
    ]
  end

  def list(topic, scenario), do: Combinations.list(topic, scenario)

  defp twister_supports(:packs) do
    [
      {"SupportGemScattershotTwo",
       "Two more projectiles for coverage. 25% less damage and 20% less skill speed. Simultaneous twisters share a one-second hit limit per target."}
    ]
  end

  defp twister_supports(:boss) do
    [
      {"SupportGemPersistence",
       "30% more Twister duration if the target stays in reach. This does not extend the Whirlwind or ground."}
    ]
  end

  defp wolf_supports(:packs) do
    [{"SupportGemFeedingFrenzy", "Wolves deal 30% more damage but take 20% more."}]
  end

  defp wolf_supports(:boss) do
    [{"SupportGemMeatShield", "Wolves take 35% less damage and deal 35% less. Favour survival in a long fight."}]
  end

  defp prioritize_packs([first, second, third, fourth], :packs), do: [first, third, second, fourth]
  defp prioritize_packs(list, :boss), do: list
end
