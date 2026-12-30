defmodule Yap.Explore.CharacterPlan.Granted do
  @moduledoc """
  Turn a granted skill into a direction without inventing a socket.
  A selected grant fixes the provider. A suggested Squire is local to
  one direction, and can never displace a required passive.
  """

  alias Yap.Calculations.{Grants, Objective, SkillRole, Squire}
  alias Yap.Trees.Graph

  def focus(%{draft: d} = ctx) do
    key = d.grant || pinned_focus(d)

    # A Knight can specify the Squire's own attack while still planning
    # the player's weapon and main skill independently.
    if key && (key != "52006" or d.style in [nil, "summons", "hybrid"]) do
      Enum.find(options(ctx), &(&1.key == key and &1.branch == d.ascendancy))
    end
  end

  defp pinned_focus(%{ascendancy: "Duelist2", mechanic: nil, synergy: nil, squire_skill: skill})
       when is_binary(skill), do: "52006"

  defp pinned_focus(d) do
    if d.mechanic == nil and d.synergy == nil do
      Enum.find(~w(52006 38813 34817 5817), &is_map_key(d.pins, &1))
    end
  end

  defp options(ctx), do: Map.get_lazy(ctx, :grants, fn -> Grants.options(ctx) end)

  def companions(%{draft: d} = ctx) do
    for grant <- required(ctx, d.ascendancy, [d.grant | Map.keys(d.pins)]),
        Grants.companion?(grant),
        do: grant.name
  end

  # A passive on the only path to a target is bought even when it was
  # never pinned. Count any companion it grants before filling sockets.
  defp required(%{tree: tree, draft: d} = ctx, asc, keys) do
    branch = Objective.branch(tree.classes[d.class], asc)
    pool = branch["base"] || branch["id"]
    pins = Enum.reject(keys, &is_nil/1)
    targets = if pool, do: Enum.filter(pins, &(tree.nodes[&1]["ascendancyId"] == pool)), else: []

    for grant <- options(ctx),
        grant.branch == asc,
        grant.key in pins or
          (targets != [] and Grants.companion?(grant) and
             unavoidable?(tree.links, branch["start"], targets, grant.key)),
        do: grant
  end

  defp unavoidable?(links, start, targets, provider) do
    reachable = Graph.reachable(links, [start], Map.delete(links, provider))
    Enum.any?(targets, &(not MapSet.member?(reachable, &1)))
  end

  def suggest(%{draft: d} = ctx, seeds) do
    with true <- d.class == "Duelist" and d.ascendancy in [nil, "Duelist2"],
         true <- d.skills == [] and is_nil(d.mechanic) and d.ascendancy_points >= 2,
         %{} = grant <- Enum.find(options(ctx), &(&1.key == "52006" and &1.branch == "Duelist2")) do
      [direction(ctx, grant) | seeds]
    else
      _ -> seeds
    end
  end

  def direction(%{draft: d}, grant) do
    {skills, weights, play, change} = strategy(grant, d)

    %{
      title: grant.name,
      branch: grant.branch,
      grant: grant,
      skills: skills,
      links: [],
      weights: weights,
      play: play,
      switch: change,
      item: nil,
      mechanic: nil
    }
  end

  defp strategy(%{effect: "SquireCompanionPlayer"}, draft) do
    attack = if draft.skills == [], do: ["SkillGemChargedSlash"], else: []
    banner = if draft.level >= 10 and draft.skills == [], do: ["SkillGemWarBanner"], else: []

    {attack ++ banner,
     %{companion_damage: 10, companion_life: 7, life_percent: 6, armour_percent: 4, evasion_percent: 4},
     "Summon your Squire through Esteemed Mentor. It attacks with its own weapon and socketed skills.",
     if(banner == [],
       do: "Use your own skills alongside your Squire.",
       else: "Attack to build Glory. Place War Banner where you and your Squire can fight inside its aura."
     )}
  end

  defp strategy(%{effect: "QueensProcessionReservationPlayer"}, _) do
    {[], %{physical_damage: 10, attack_damage: 8, movement_speed: 6, life_percent: 6, armour_percent: 4},
     "Activate Queen’s Procession and sprint through enemies. A swarm hit also hits you.",
     "Unlock Devotion to the King in the endgame Ritual encounter before switching. Check stun buildup and recovery."}
  end

  defp strategy(%{effect: effect}, draft) when effect in ["BloodstalkerPlayer", "IntoTheShadowsPlayer"] do
    attack =
      if draft.level >= 22 and draft.style != "melee" do
        "SkillGemWhirlingBlades"
      else
        "SkillGemViperStrike"
      end

    skills = if draft.skills == [], do: [attack], else: []

    {skills, %{attack_damage: 8, physical_damage: 8, evasion_percent: 5, life_percent: 4},
     "Enter Stealth to set up an ambush.", "Attack from Stealth with a skill that benefits from ambushing."}
  end

  defp strategy(%{effect: effect}, draft)
       when effect in ["HonourboundBladeEmpowermentPlayer", "MountedChargePlayer"] do
    skills = if draft.skills == [], do: ["SkillGemChargedSlash"], else: []

    {skills, %{attack_damage: 9, attack_speed: 7, armour_percent: 5, life_percent: 5},
     "Attack with your weapon to build resources.", "Check the activation conditions before committing your resources."}
  end

  defp strategy(grant, _) do
    weights =
      cond do
        "Companion" in grant.types -> %{companion_damage: 10, companion_life: 7}
        "Minion" in grant.types -> %{minion_damage: 10, minion_life: 7}
        "Attack" in grant.types and "Hit" in grant.types -> %{attack_damage: 8}
        "Spell" in grant.types and "Hit" in grant.types -> %{spell_damage: 8}
        true -> %{}
      end

    {[], Map.merge(%{life_percent: 6, evasion_percent: 3}, weights),
     "Allocate #{grant.provider} to unlock #{grant.name}.",
     "This target verifies the provider. Check the skill’s activation conditions, sockets and costs in game."}
  end

  def setup(ctx, goal, direction) do
    goal =
      case direction do
        %{grant: grant} -> %{goal | pins: Map.put_new(goal.pins, grant.key, true)}
        _ -> goal
      end

    grants = required(ctx, goal.ascendancy, Map.keys(goal.pins))

    with :ok <- unlocked(ctx.draft, goal),
         {:ok, squire} <- squire(ctx, grants) do
      {:ok, goal, grants, squire}
    end
  end

  defp unlocked(%{ritual_unlocked: false}, %{pins: %{"38813" => _}}), do: {:error, :ritual}
  defp unlocked(_, _), do: :ok

  defp squire(ctx, grants) do
    case Enum.find(grants, &(&1.effect == "SquireCompanionPlayer")) do
      nil -> {:ok, nil}
      grant -> Squire.target(ctx, grant)
    end
  end

  # These grants need a compatible skill, even if the provider is
  # connected and the character has enough points to buy it.
  @dependencies [
    {"34567", "Archon of Chayula needs a chaos hit to build Glory."},
    {"28745", "Apocalypse needs a hit that can deal elemental damage to build Glory."},
    {"37782", "Align Fate needs a damaging spell you can cast without channelling or a cooldown."},
    {"4197", "Moment of Vulnerability needs a hit and a target primed for immobilisation."},
    {"12882", "Elemental Storm needs a spell that can deal elemental damage and critically hit."}
  ]

  def dependent, do: Enum.map(@dependencies, &elem(&1, 0))

  @payoffs %{
    "34817" => {:decay, "Herald of Chayula needs a player attack that can inflict Decay."},
    "5817" => {:mirage, "Mirage Deadeye needs a player projectile and a separate, compatible socket."}
  }

  # Routing can recognize a potential trigger. Only a fitted set
  # establishes a usable attack and (for Mirage) an independent payload.
  def confirm(branches, encounter) do
    Enum.map(branches, fn branch ->
      with true <- branch.verified,
           {key, reason} <- payoff(branch),
           false <- Enum.any?(encounter.results, &(&1.key == key and &1.facts[:status] == :conditional)) do
        %{branch | verified: false, reason: reason}
      else
        _ -> branch
      end
    end)
  end

  defp payoff(%{key: "34567", requires: :decay}), do: {:decay, "Charge Archon with a chaos hit or a Herald explosion."}
  defp payoff(branch), do: @payoffs[branch.key]

  # A separate opening spell may be the only way to use the requested
  # grant. These are candidates only. The actual links, critical chance,
  # conversion and cooldown still have to pass check_focus/2.
  def spell_openers(draft, pool) do
    requested = [draft.grant | Map.keys(draft.pins)]

    case Enum.find(~w(37782 12882), &(&1 in requested)) do
      nil ->
        nil

      grant ->
        for {key, %{role: :damage, reason: :lead, spell: spell, tags: types}} <- pool,
            spell != nil,
            spell_for?(grant, spell, types),
            into: MapSet.new(),
            do: key
    end
  end

  defp spell_for?("12882", spell, types), do: "Hit" in types and SkillRole.spell_damage?(spell, %{}, %{}, :elemental)
  defp spell_for?("37782", _, types), do: not Enum.any?(~w(Channel Buff Cooldown Triggered), &(&1 in types))

  def check_focus(draft, branches) do
    requested = [draft.grant | Map.keys(draft.pins)]
    payoffs = for {id, {_, reason}} <- @payoffs, do: {id, reason}

    missing =
      Enum.find(@dependencies ++ payoffs, fn {key, _} ->
        key in requested and not Enum.any?(branches, &(&1.key == key and &1.verified))
      end)

    case missing do
      nil -> :ok
      {_, reason} -> {:error, {:blocked, reason}}
    end
  end

  def verify(%{grants: grants}, input, report) do
    critical = Enum.any?(grants, &(&1.effect in ["ElementalStormPlayer", "ElementalExpressionTriggeredPlayer"]))
    personal = Enum.any?(grants, &("Hit" in &1.types and "Minion" not in &1.types))

    cond do
      not Enum.all?(grants, &Grants.active?(input, &1)) ->
        {:error, :grant}

      personal && report.blockers[:generic_damage] ->
        {:error, {:blocked, hd(report.blockers.generic_damage)}}

      critical and Map.get(report.totals, :no_critical_hits, 0) > 0 ->
        {:error, {:blocked, "This skill requires a critical hit. Resolute Technique prevents critical hits."}}

      critical and Map.get(report.totals, :no_elemental_damage, 0) > 0 ->
        {:error, {:blocked, "This skill needs elemental damage. Your weapon prevents it."}}

      Enum.any?(grants, &(&1.effect == "HonourboundBladeEmpowermentPlayer")) and
          not SkillRole.manual_strike?(input, report.totals) ->
        {:error, {:blocked, "Honourbound needs a strike to release Waves of Justice."}}

      true ->
        :ok
    end
  end
end
