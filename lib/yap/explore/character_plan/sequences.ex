defmodule Yap.Explore.CharacterPlan.Sequences do
  @moduledoc """
  Turn a reviewed interaction into a target. The order of play comes
  from effect dependencies. The main skill decides the build priorities
  even if a different gem comes first in the player's required list.
  """

  alias Yap.Calculations.Chains.Orbit
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Synergies.{Checks, Combinations, Evidence, Hit, Links, Recipes, Sequence, Triggers}
  alias Yap.Explore.CharacterPlan.{Partnerships, Projectiles, Spenders, Style}
  alias Yap.Explore.SkillConditions

  # A second skill can depend on a producer even when another skill
  # leads the direction. Verify the added rows again on the final set.
  def complete(%{draft: %{style: nil}}, skills), do: skills

  def complete(ctx, skills) do
    index = Style.index(ctx)

    projectile = Enum.any?(skills, &index[&1][:player_projectile])

    extras = [
      if("SkillGemDarkEffigy" in skills, do: "SkillGemEssenceDrain"),
      if(Orbit.consumer() in skills and not Enum.any?(skills, &Orbit.producer?/1), do: Orbit.producer()),
      if(not projectile, do: fallback_director(ctx, skills))
    ]

    Enum.uniq(skills ++ Enum.reject(extras, &is_nil/1))
  end

  # A ranged action can be a grenade or a projectile fired by a proxy.
  # An eligible player attack still has to pass the final payment check.
  def fallback_director(%{draft: %{style: nil}}, _), do: nil

  def fallback_director(ctx, skills) do
    key = "SkillGemPermafrostBolts"

    if is_map_key(ctx.draft.pins, "37523") and key not in skills do
      index = Style.index(ctx)

      crossbow_totem =
        Enum.any?(skills, fn id ->
          case index[id] do
            %{style: "totems", ballista: true} -> ctx.draft.weapon in [nil, "crossbow"]
            %{style: "totems"} -> ctx.draft.weapon == "crossbow"
            _ -> false
          end
        end)

      if crossbow_totem and index[key][:player_projectile] == true, do: key
    end
  end

  def dependencies(%{draft: %{style: nil}}, _, _, _, _, _), do: {:ok, []}

  def dependencies(ctx, %{skills: rows, direction: direction} = setup, input, report, cost, sequence) do
    index = Style.index(ctx)
    keys = Enum.map(rows, & &1["id"])
    topic = sequence && sequence.topic

    issues =
      cond do
        "SkillGemDarkEffigy" in keys and topic != :dark_effigy ->
          recipe = Recipes.get(:dark_effigy, ctx.draft.scenario, :debuff)
          {_, issues} = Checks.evaluate(recipe, ctx.draft.scenario, input, report, cost, setup.totem_director)
          [{:note, "Use Essence Drain to give Dark Effigy a target."} | issues]

        topic not in [:dark_effigy, :shockwave_totem] and Enum.any?(keys, &match?(%{style: "totems"}, index[&1])) ->
          Triggers.check(:totem, %{
            input: input,
            report: report,
            skills: Checks.linked_skills(input, report),
            totem_director: setup.totem_director
          })

        true ->
          []
      end

    combat = Context.build(input, report, rows, ctx.gems, scenario: ctx.draft.scenario)
    issues = issues ++ Partnerships.dependencies(combat, keys, direction)

    issues =
      if Orbit.consumer() in keys and not (topic == :decay and sequence.id == Orbit.producer()) do
        case Orbit.supply(combat) do
          {:ok, source} -> [{:note, "Use #{source} to Impale the enemy before channelling Blade Vortex."} | issues]
          {_, reason} -> [{:blocked, reason} | issues]
        end
      else
        issues
      end

    # The sequence checks its provider. Discovery verifies a positive
    # activation in this encounter before it can return a choice.
    checked = topic == :blades or match?(%{discovery: %{effect: :extra_knives}}, direction)
    rows = if checked, do: Enum.reject(rows, &(&1["id"] == "SkillGemEclipse")), else: rows
    gates = SkillConditions.check(combat, rows)

    case Keyword.get(issues, :blocked) || List.first(gates.blocks) do
      nil ->
        combo =
          if gates.strike do
            ["Build Combo with #{gates.strike} before using #{Enum.join(gates.combo, " or ")}."]
          else
            []
          end

        {:ok, Keyword.values(issues) ++ gates.instructions ++ combo ++ gates.warnings}

      reason ->
        {:error, {:blocked, reason}}
    end
  end

  def suggested(:twister, "Huntress"), do: "Huntress1"
  def suggested(:companions, "Huntress"), do: "Huntress2"
  def suggested(:viper, "Shadow"), do: "Shadow1"
  def suggested(:blades, "Shadow"), do: "Shadow1"

  def suggested(topic, class) do
    case Combinations.suggested(class) do
      {^topic, asc} -> asc
      _ -> nil
    end
  end

  def options(draft, topic) do
    Recipes.list(topic, draft.scenario)
    |> Enum.reject(&(:kill in &1.checks and draft.scenario == :boss))
    |> Enum.filter(&fits_sockets?(&1, draft.support_limit))
    |> Enum.filter(&matches?(topic, &1, draft.skills))
    |> Enum.sort_by(fn recipe ->
      -Enum.count(recipe.steps, &(&1.skill in draft.skills))
    end)
  end

  # Count required links per skill. Optional upgrades must never hide
  # an otherwise usable rotation from the focus picker.
  defp fits_sockets?(recipe, limit) do
    Enum.all?(required_groups(recipe.steps), fn {_, ids} -> length(ids) <= limit end)
  end

  defp matches?(:companions, recipe, skills) do
    companions = Enum.filter(skills, &(&1 in ~w(SkillGemTameBeast SkillGemRhoaMount)))
    Enum.all?(companions, fn key -> Enum.any?(recipe.steps, &(&1.skill == key)) end)
  end

  defp matches?(_, _, _), do: true

  # A requested dependency alone doesn't mean the user wants its
  # consumer. Recognise an explicit Twister or a full requested group.
  def requested(draft) do
    candidates =
      for {topic, _, main} <- Recipes.topics(),
          main in draft.skills,
          recipe <- options(draft, topic),
          ids = Enum.map(recipe.steps, & &1.skill),
          requested?(topic, ids, draft.skills),
          do: {length(ids -- draft.skills), -length(ids), {:skill, topic, recipe.id}}

    case Enum.sort(candidates) do
      [] -> nil
      [{_, _, request} | _] -> request
    end
  end

  defp requested?(:twister, ids, skills) do
    required =
      Enum.filter(
        skills,
        &(&1 in ~w(SkillGemWhirlingSlash SkillGemWhirlwindLance SkillGemExplosiveSpear SkillGemCombatFrenzy))
      )

    Enum.all?(required, &(&1 in ids))
  end

  defp requested?(:companions, _, _), do: false
  defp requested?(topic, _, _) when topic in [:dark_effigy, :cross_slash], do: true

  defp requested?(:blades, ids, skills) do
    if "SkillGemEclipse" in skills or "SkillGemGrimBargain" in skills do
      "SkillGemEclipse" in ids
    else
      "SkillGemShroud" in ids
    end
  end

  defp requested?(:viper, [_], _), do: false
  defp requested?(_, [main], [main]), do: true
  defp requested?(_, ids, skills), do: length(ids) >= 2 and ids -- skills == []

  def mechanic(:viper, :opening), do: :all_hits
  def mechanic(:viper, :stack), do: :stack
  def mechanic(:viper, :bite), do: :necrotic
  def mechanic(:companions, :pair), do: :two
  def mechanic(:companions, :rhoa), do: :two
  def mechanic(:companions, :trio), do: :three
  def mechanic(_, _), do: nil

  def enrich(_, %{sequence: _} = dir), do: dir

  def enrich(d, dir) do
    case dir.mechanic do
      :stack ->
        attach(d, dir, :viper, :stack)

      :all_hits ->
        attach(d, dir, :viper, :opening)

      :necrotic ->
        id = if "SkillGemVipersBite" in dir.skills, do: :bite, else: :opening
        attach(d, dir, :viper, id)

      :three ->
        if Enum.all?(~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount), &(&1 in dir.skills)) do
          attach(d, dir, :companions, :trio)
        else
          dir
        end

      :two ->
        cond do
          "SkillGemWolfPack" not in dir.skills -> dir
          "SkillGemTameBeast" in dir.skills -> attach(d, dir, :companions, :pair)
          "SkillGemRhoaMount" in dir.skills -> attach(d, dir, :companions, :rhoa)
          true -> dir
        end

      _ ->
        dir
    end
  end

  def attach(draft, dir, topic, id) do
    recipe = Recipes.get(topic, draft.scenario, id)
    steps = Enum.map(recipe.steps, & &1.skill)
    direction = %{dir | skills: Enum.uniq(dir.skills ++ steps)}
    direction = Map.put(direction, :sequence, {topic, id})

    if dir.mechanic do
      case id do
        :bite ->
          %{
            direction
            | title: "Necrotic poison · Viper's Bite",
              switch: "Use Viper’s Bite on the same enemy before the poison expires."
          }

        :opening when dir.mechanic == :necrotic ->
          %{direction | title: "Necrotic poison · Lethal Venom"}

        :rhoa ->
          %{direction | title: "Wolves and a Rhoa"}

        :pair when draft.synergy == :companions ->
          %{direction | title: "Wolves and a captured Beast"}

        _ ->
          direction
      end
    else
      {play, switch, priorities} = guidance(topic, id)
      title = "#{Recipes.label(topic)} · #{recipe.title}"
      %{direction | title: title, play: play, switch: switch, weights: priorities}
    end
  end

  defp guidance(:blades, id) do
    switch =
      case id do
        :ambush -> "Use Shroud to enter Stealth. Attack normally while it recovers."
        :eclipse -> "Start with ordinary attacks. Reserve Spirit for Grim Bargain and build Glory before using Eclipse."
      end

    {"Use a dagger to throw knives.", switch,
     %{
       physical_damage: 10,
       projectile_damage: 8,
       attack_damage: 7,
       critical_damage: 7,
       attack_speed: 5,
       evasion_percent: 4,
       life_percent: 4
     }}
  end

  defp guidance(:twister, :fire) do
    {"Build Pin with Whirling Slash, then spend the Frenzy Charge to set up Ignited Ground.",
     "While you lack a charge or Spirit, use Whirling Slash directly into Twister.",
     %{
       projectile_damage: 8,
       physical_damage: 7,
       fire_damage: 7,
       elemental_damage: 5,
       skill_speed: 5,
       accuracy_percent: 4,
       skill_duration: 4,
       life_percent: 3,
       evasion_percent: 3
     }}
  end

  defp guidance(:twister, :riposte) do
    {"Use a spear and a buckler or targe that grants Parry to prime Moonbeams.",
     "If you miss the parry, use the Whirlwind on its own.",
     %{
       projectile_damage: 9,
       attack_damage: 7,
       attack_speed: 6,
       accuracy_percent: 5,
       skill_speed: 4,
       life_percent: 4,
       evasion_percent: 3
     }}
  end

  defp guidance(:twister, :ranged) do
    {"Place the Whirlwind at range and send Twister through it.",
     "Use Whirling Slash at close range until you can cut Whirlwind Lance.",
     %{
       projectile_damage: 10,
       attack_damage: 7,
       skill_duration: 7,
       area_of_effect: 4,
       skill_speed: 4,
       accuracy_percent: 4,
       life_percent: 3,
       evasion_percent: 3
     }}
  end

  defp guidance(:twister, :close) do
    {"Build a Whirlwind around you, then consume it with Twister.",
     "Start with a spear. Stay inside the storm until Twister makes contact.",
     %{
       projectile_damage: 9,
       attack_damage: 8,
       attack_speed: 6,
       physical_damage: 5,
       skill_speed: 4,
       accuracy_percent: 4,
       life_percent: 3,
       evasion_percent: 3
     }}
  end

  defp guidance(:viper, :spread) do
    {"Use Herald of Plague to carry poison from one enemy to the next.",
     "Use Viper Strike on its own until you have the Spirit to add the Herald.",
     %{poison: 10, duration: 7, physical_damage: 5, evasion_percent: 3}}
  end

  defp guidance(:companions, :wolves) do
    {"Start with Wolf Pack as your only companion type.",
     "Add a second type after unlocking permission and enough Spirit.",
     %{companion_damage: 10, companion_life: 7, companion_efficiency: 7, reservation: 4, life_percent: 3}}
  end

  defp guidance(:lightning_arrow, :thunder) do
    {"Use a bow and Lightning Rod to set up a Herald of Thunder chain through a pack.",
     "Skip the Herald against an isolated boss or until you can reserve its Spirit.",
     %{
       lightning_damage: 10,
       elemental_attack: 8,
       projectile_damage: 6,
       herald_efficiency: 5,
       attack_speed: 5,
       skill_speed: 4,
       life_percent: 3
     }}
  end

  defp guidance(:lightning_arrow, id) do
    play =
      if id == :rod,
        do: "Use Lightning Arrow to trigger bursts from nearby rods.",
        else: "Use Lightning Arrow to reach nearby targets."

    {play, "Start with a bow. You can use this sequence without Shock.",
     %{
       lightning_damage: 10,
       elemental_attack: 8,
       projectile_damage: 6,
       attack_speed: 5,
       skill_speed: 4,
       life_percent: 3
     }}
  end

  defp guidance(:fragmentation, :shatter) do
    {"Use a crossbow to Freeze a target and consume that Freeze for shrapnel.",
     "If the target resists Freeze, keep firing direct bolts.",
     %{
       cold_damage: 10,
       projectile_damage: 8,
       attack_damage: 6,
       elemental_attack: 5,
       life_percent: 4,
       armour_percent: 3,
       evasion_percent: 3
     }}
  end

  defp guidance(:fragmentation, :shot) do
    {"Use Fragmentation Rounds for direct crossbow hits.",
     "Load the rounds before firing. Direct hits work even when you cannot Freeze the target.",
     %{
       physical_damage: 9,
       projectile_damage: 8,
       attack_damage: 6,
       attack_speed: 5,
       life_percent: 4,
       armour_percent: 3,
       evasion_percent: 3
     }}
  end

  defp guidance(:essence_drain, id) do
    play =
      if id == :contagion,
        do: "Spread both chaos debuffs through a pack.",
        else: "Keep Essence Drain active on one target."

    {play, "Use Essence Drain alone if no nearby enemies can carry the debuffs.",
     %{chaos_damage: 10, spell_damage: 8, skill_duration: 6, cast_speed: 4, shield_percent: 4}}
  end

  defp guidance(:ice_nova, id) do
    play =
      if id == :frostbolt,
        do: "Use Frostbolt to centre Ice Nova away from you.",
        else: "Use Ice Nova when enemies close in."

    {play, "Start with Ice Nova on its own. Add Frostbolt to reach distant targets.",
     %{cold_damage: 10, spell_damage: 8, area_of_effect: 6, cast_speed: 5, shield_percent: 4, mana_regen: 3}}
  end

  defp guidance(:shockwave_totem, id) do
    play =
      if id == :eruption,
        do: "Time Shockwave Totem’s slams to erupt Jagged Ground.",
        else: "Use the totem for sustained slams."

    {play, "Place the totem within slam range. Adding Earthquake requires a mace.",
     %{totem_damage: 10, physical_damage: 8, area_of_effect: 7, life_percent: 5, armour_percent: 4}}
  end

  defp guidance(:volcano, :magma) do
    {"Use a Wyvern attack to get more eruptions from your volcano.",
     "Channel Volcano alone until you have a talisman and enough room for a bounce.",
     %{fire_damage: 10, elemental_damage: 8, projectile_damage: 7, skill_duration: 6, spell_damage: 5, life_percent: 4}}
  end

  defp guidance(:volcano, :channel) do
    {"Stay in human form and focus on Volcano’s initial eruption.",
     "Increase cast speed to spend less time channelling.",
     %{fire_damage: 10, spell_damage: 8, area_of_effect: 7, cast_speed: 5, life_percent: 4}}
  end

  defp guidance(:volcano, id) when id in [:bear, :staff_slam] do
    {"Slam your volcano to release another spray of projectiles.",
     "Channel Volcano on its own until your slam can reach it.",
     %{fire_damage: 10, area_of_effect: 7, skill_duration: 6, spell_damage: 5, life_percent: 5}}
  end

  defp guidance(:cross_slash, :predator) do
    {"Use Pounce to mark an enemy for Cross Slash.", "Use Lunar Assault until both Werewolf attacks are available.",
     %{attack_damage: 10, area_of_effect: 7, attack_speed: 6, life_percent: 5, evasion_percent: 4}}
  end

  defp guidance(:dark_effigy, :debuff) do
    {"Apply a chaos debuff so Dark Effigy has a target.", "Use Essence Drain alone until you can place the totem.",
     %{chaos_damage: 10, totem_damage: 8, skill_duration: 7, spell_damage: 6, shield_percent: 4}}
  end

  defp guidance(:flame_wall, _) do
    {"Cast Flame Wall across the path of your projectiles.",
     "Start with the weapon attack. Add Flame Wall when you can keep both skills on one set.",
     %{projectile_damage: 10, attack_damage: 8, fire_damage: 7, attack_speed: 6, life_percent: 4}}
  end

  defp guidance(:falling_thunder, id) do
    play =
      if id == :power,
        do: "Turn Shock into a Power Charge for Falling Thunder.",
        else: "Use Falling Thunder for its melee slam."

    {play, "The melee slam works without Shock or a Power Charge.",
     %{lightning_damage: 10, elemental_attack: 8, attack_damage: 7, attack_speed: 6, evasion_percent: 4}}
  end

  defp guidance(:charged_slash, id) do
    play =
      if id == :ready,
        do: "Use Bloodied Blade to set up a spinning Charged Slash.",
        else: "Fight with a sword using the frontal slash."

    {play, "Start with frontal slashes. Check your stance before switching to projectiles.",
     %{
       lightning_damage: 10,
       elemental_attack: 8,
       attack_damage: 7,
       attack_speed: 6,
       life_percent: 4,
       armour_percent: 3,
       evasion_percent: 3
     }}
  end

  # Only redirect starter weights. Explicit priorities are merged afterwards.
  def adapt(%{sequence: {:blades, id}} = direction, effects, draft) do
    weights =
      if Map.get(effects, :no_critical_hits, 0) > 0 do
        Map.delete(direction.weights, :critical_damage)
      else
        direction.weights
      end

    guidance =
      if Map.get(effects, :only_fire, 0) > 0 do
        "Scale fire damage on dagger hits. Avatar of Fire removes the physical hit needed for Impale."
      else
        "Scale physical dagger hits. Impale rewards landing further hits."
      end

    direction = %{direction | play: guidance, weights: weights}

    # The explicitly required skills are merged back after choosing the
    # source. Grim Bargain can still grant its independent ambush bonus.
    fortune =
      Map.has_key?(draft.pins, "63282") or
        (Recipes.needs_fortune?(effects) and "SkillGemGrimBargain" not in draft.skills)

    if id == :eclipse and direction.branch == "Shadow1" and fortune do
      Map.merge(direction, %{
        fortune: true,
        title: "Whirling Blades · Eclipse with Dark Fortune",
        switch: "Use Dark Fortune to gain Darkness without critical hits. Activate Eclipse at 100 Glory.",
        skills: List.delete(direction.skills, "SkillGemGrimBargain")
      })
    else
      direction
    end
  end

  def priorities(%{weights: weights}, %{only_fire: n}) when n > 0 do
    non_fire = [:physical_damage, :lightning_damage, :cold_damage, :chaos_damage]

    case Map.values(Map.take(weights, non_fire)) do
      [] ->
        weights

      removed ->
        fire = max(Map.get(weights, :fire_damage, 0), Enum.max(removed))
        weights |> Map.drop(non_fire) |> Map.put(:fire_damage, fire)
    end
  end

  @damage_goals %{
    "lightning" => :lightning_damage,
    "cold" => :cold_damage,
    "fire" => :fire_damage,
    "chaos" => :chaos_damage
  }

  # Inferred priorities follow the hit after equipment conversion. Resolve
  # all sources at once so opposing conversions never feed each other.
  # The player’s explicit weights are applied afterwards.
  def priorities(%{weights: weights} = direction, effects) do
    sources = for {element, goal} <- @damage_goals, element != "chaos", is_map_key(weights, goal), do: element

    redirected =
      for element <- sources,
          target <- Hit.convert([element], effects),
          reduce: Map.drop(weights, Enum.map(sources, &@damage_goals[&1])) do
        goals ->
          value = weights[@damage_goals[element]]
          Map.update(goals, @damage_goals[target], value, &max(&1, value))
      end

    cond do
      sources == [] or Enum.any?(~w(fire cold lightning), &is_map_key(redirected, @damage_goals[&1])) ->
        redirected

      match?(%{sequence: {:lightning_arrow, _}}, direction) ->
        redirected
        |> Map.drop([:elemental_attack, :elemental_damage])
        |> Map.merge(%{chaos_damage: 10, attack_damage: 8})

      true ->
        Map.drop(redirected, [:elemental_attack, :elemental_damage])
    end
  end

  defp recipe(%{sequence: {topic, id}} = direction, scenario) do
    recipe = Recipes.get(topic, scenario, id)
    if direction[:fortune], do: Recipes.fortune(recipe), else: recipe
  end

  def link(ctx, %{sequence: _} = direction, rows) do
    recipe = recipe(direction, ctx.draft.scenario)
    keys = Sequence.keys(recipe)
    verified = Evidence.verified(ctx.gems, ctx.draft.gem_revision, keys)
    snapshot = %{"skills" => rows, "allocated" => %{}}

    steps = Links.adapt(recipe.steps, ctx.effects)

    with [] <- charge_issues(recipe.checks, ctx.effects[:charge_redirect]),
         {:ok, result} <- Links.preview(ctx.tree, ctx.gems, verified, snapshot, "1", steps) do
      {:ok, result.rows}
    else
      [{:blocked, _} = issue] -> {:error, issue}
      {:error, reason} -> {:error, {:blocked, reason}}
    end
  end

  def link(_, _, rows), do: {:ok, rows}

  # A fixed keystone redirects the charge on every weapon. Do not retry
  # the same impossible sequence across every item and tree variant.
  defp charge_issues(checks, redirect) do
    cond do
      :power in checks -> Triggers.charge(redirect, :power)
      :spend_frenzy in checks or :parry in checks -> Triggers.charge(redirect, :frenzy)
      true -> []
    end
  end

  def required(ctx, dir) do
    Map.merge(recipe_links(ctx, dir), dir[:sockets] || %{}, fn _, left, right -> Enum.uniq(left ++ right) end)
  end

  defp recipe_links(ctx, %{sequence: _} = dir) do
    steps = recipe(dir, ctx.draft.scenario).steps |> Links.adapt(ctx.effects)
    required_groups(steps)
  end

  defp recipe_links(_, _), do: %{}

  defp required_groups(steps) do
    Enum.reduce(steps, %{}, fn step, acc ->
      links = Enum.map(step.links, &elem(&1, 0))
      Map.update(acc, step.skill, links, &Enum.uniq(&1 ++ links))
    end)
  end

  def verify(ctx, %{direction: dir} = setup, input, report, cost) do
    with {:ok, primary} <- primary(ctx, setup, input, report, cost) do
      # An optional Ascendancy grant can add steps of its own. Preserve
      # the paid placement or charging sequence before combining them.
      case dir do
        %{glory: cycle} ->
          {:ok, guide(ctx, cost, :glory, cycle.builder, Spenders.steps(ctx, cycle))}

        %{copy: copy} ->
          steps = Projectiles.steps(ctx, dir, primary)
          sequence = primary || guide(ctx, cost, :projectiles, copy.attack, steps)
          {:ok, %{sequence | steps: steps}}

        _ ->
          {:ok, primary}
      end
    end
  end

  defp guide(ctx, cost, topic, key, steps) do
    %{topic: topic, id: key, scenario: ctx.draft.scenario, cost: cost, steps: steps, issues: []}
  end

  defp primary(ctx, %{direction: %{sequence: {topic, id}} = direction, skills: rows} = setup, input, report, cost) do
    scenario = ctx.draft.scenario
    recipe = recipe(direction, scenario)
    {steps, issues} = Checks.evaluate(recipe, scenario, input, report, cost, setup.totem_director)

    case List.keyfind(issues, :blocked, 0) do
      nil ->
        instructions = for step <- steps, do: instruction(step, rows, ctx.gems)
        {:ok, %{topic: topic, id: id, scenario: scenario, cost: cost, steps: instructions, issues: issues}}

      {:blocked, reason} ->
        {:error, {:blocked, reason}}
    end
  end

  defp primary(ctx, %{direction: %{chain: _}} = setup, input, report, cost) do
    Yap.Explore.CharacterPlan.Chains.verify(ctx, setup, input, report, cost)
  end

  defp primary(_, _, _, _, _), do: {:ok, nil}

  defp instruction(step, rows, gems) do
    row = Enum.find(rows, &(&1["id"] == step.skill))

    links =
      for {key, reason} <- step.links ++ step.suggestions,
          id <- row["supports"],
          gem = gems[id],
          id == key or (gem["families"] != [] and gem["families"] == gems[key]["families"]),
          # A different tier can change both the bonus and the drawback.
          explanation = if(id == key, do: reason, else: gem["description"]),
          is_binary(explanation),
          uniq: true,
          do: %{name: gem["name"], reason: explanation}

    %{skill: step.skill, name: gems[step.skill]["name"], instruction: step.instruction, links: links}
  end

  def notes(nil), do: []

  def notes(sequence) do
    encounter = Keyword.fetch!(Recipes.scenarios(), sequence.scenario)

    lines =
      for {step, i} <- Enum.with_index(sequence.steps, 1) do
        links = Enum.map(step.links, &"   #{&1.name} · #{&1.reason}")
        Enum.join(["#{i}. #{step.name} · #{step.instruction}" | links], "\n")
      end

    reservation = if sequence.cost.base > 0, do: ["#{sequence.cost.base} base Spirit across this set."], else: []
    conditions = for {_, text} <- sequence.issues, do: text
    [Enum.join([encounter | lines], "\n") | reservation ++ conditions]
  end
end
