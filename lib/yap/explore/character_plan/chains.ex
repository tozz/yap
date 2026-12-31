defmodule Yap.Explore.CharacterPlan.Chains do
  @moduledoc """
  Use a verified payoff, the player's required attack and compatible hands
  to seed character planning. Recheck the chain against the resulting tree.
  """
  alias Yap.Calculations.{Chains, Equipment, Progression, SkillRole}
  alias Yap.Gems.Scaling
  alias Yap.Calculations.Chains.{Mirage, Orbit, Validation}
  alias Yap.Explore.CharacterPlan.{Partnerships, Style}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Explore.{Availability, CharacterPlan.Granted}

  def candidates(%{draft: d} = ctx, grant) do
    grants = Map.get_lazy(ctx, :grants, fn -> Yap.Calculations.Grants.options(ctx) end)

    herald =
      Enum.find(grants, &(&1.effect == "HeraldOfChayulaPlayer" and &1.key == "34817" and &1.branch == "Monk3"))

    mirage = Enum.find(grants, &(&1.id == Mirage.provider() and &1.key == "5817" and &1.branch == "Ranger1"))

    cond do
      not is_nil(grant) and grant == mirage ->
        kind = if flame?(ctx), do: :vortex, else: :mirage
        alternatives(ctx, kind, mirage)

      grant != nil and grant != herald ->
        []

      d.mechanic != nil ->
        []

      is_nil(grant) and flame?(ctx) ->
        manual = alternatives(ctx, :vortex, nil)

        if mirage && d.ascendancy in [nil, "Ranger1"] && d.ascendancy_points >= 2 do
          manual ++ alternatives(ctx, :vortex, mirage)
        else
          manual
        end

      not is_nil(herald) and
        (grant == herald or d.ascendancy == "Monk3" or
           (d.class == "Monk" and is_nil(d.ascendancy) and d.skills == [])) and d.ascendancy_points >= 2 ->
        alternatives(ctx, :decay, herald)

      true ->
        []
    end
  end

  # Don't spend a complete tree search on a requested payoff when the
  # proposed bar has no candidate attack. The final set still has to
  # prove its weapon, active links and independent Mirage socket.
  def required(%{draft: d} = ctx, dir, skills, flags) do
    requested = [d.grant | Map.keys(d.pins)]

    cond do
      "34567" in requested and Map.get(flags, :only_fire, 0) > 0 -> Granted.check_focus(d, [])
      dir[:chain] != nil or dir[:swap] != nil -> :ok
      not Enum.any?(~w(34817 5817), &(&1 in requested)) -> :ok
      complement(ctx, dir, skills, flags) != nil -> :ok
      true -> Granted.check_focus(d, [])
    end
  end

  # A sequence can supply another Ascendancy action without giving up
  # its original payoff. Check only the skills already on this set.
  def complement(_, %{chain: _}, _, _), do: nil
  def complement(_, %{swap: _}, _, _), do: nil
  def complement(%{draft: %{ascendancy_points: n}}, _, _, _) when n < 2, do: nil

  def complement(ctx, %{branch: "Monk3"}, skills, flags) do
    if Map.get(flags, :only_fire, 0) <= 0 do
      partner(ctx, :decay, "34817", Chains.provider(:decay), skills)
    end
  end

  def complement(ctx, %{branch: "Ranger1"}, skills, flags) do
    if Map.get(flags, :no_projectile_attacks, 0) <= 0 do
      partner(ctx, :mirage, "5817", Mirage.provider(), skills)
    end
  end

  def complement(_, _, _, _), do: nil

  defp partner(ctx, kind, key, origin, skills) do
    d = ctx.draft

    if Enum.any?(ctx.grants, &(&1.key == key and &1.id == origin and &1.branch == d.ascendancy)) do
      ids = for id <- skills, ctx.gems[id]["kind"] == "skill", do: ctx.gems[id]["id"]
      data = Scaling.reviewed(d.gem_revision, [origin | ids])
      rank = Progression.rank(d.level)

      proof =
        case kind do
          :mirage -> Mirage.evidence(data, rank)
          :decay -> Chains.evidence(kind, data, rank)
        end

      if proof do
        Enum.find_value(skills, fn id ->
          gem = ctx.gems[id]

          with [main | _] = parts <- data[gem["id"]]["effects"],
               :damage <- SkillRole.role(gem, parts),
               %{} <- Chains.attack(kind, main, proof, parts) do
            %{kind: kind, provider: key, attack: id}
          else
            _ -> nil
          end
        end)
      end
    end
  end

  defp flame?(ctx) do
    Enum.any?(ctx.draft.availability.required, fn key ->
      case Equipment.describe(ctx.gear, key) do
        {:ok, %{reviewed: true, grants: grants}} -> Chains.provider(:vortex) in grants
        _ -> false
      end
    end)
  end

  defp alternatives(%{draft: d} = ctx, kind, grant) do
    explicit = not is_nil(grant) and (d.grant != nil or is_map_key(d.pins, grant.key))
    roles = SkillRole.classify(ctx.gems, d.gem_revision, d.skills)
    attacks = for {key, :damage} <- roles, do: key

    weapons =
      case kind do
        :vortex -> ["Bow"]
        _ when not is_nil(d.weapon) -> Style.types(d.weapon)
        _ -> Availability.required_weapons(d.availability, ctx.picker)
      end

    orbit = kind == :decay and d.style == "hybrid" and Orbit.consumer() in attacks
    preferred = if orbit, do: [Orbit.producer() | attacks], else: attacks
    pool = Chains.discover(kind, ctx.gems, d.gem_revision, d.level, preferred, weapons)

    pool =
      if d.style in [nil, "hybrid"] do
        pool
      else
        index = Style.index(ctx)
        Enum.filter(pool, &Style.accepts?(d.style, index[&1.key]))
      end

    required = Enum.filter(pool, &(&1.key in attacks))
    # An inferred payoff should use the player's chosen damage skill.
    # An explicit grant can justify finding a second, compatible attack.
    selected =
      cond do
        orbit -> Enum.filter(pool, &(&1.key == Orbit.producer()))
        required != [] -> required
        attacks != [] and not explicit -> []
        true -> (Enum.uniq_by(pool, & &1.weapons) ++ pool) |> Enum.uniq_by(& &1.key)
      end

    # Keep the quick, direct catalogue query short. A character search
    # already spreads alternatives across leads and has its own budget.
    max_count =
      cond do
        d.style != nil -> length(selected)
        explicit -> 3
        true -> 1
      end

    selected
    |> Enum.take(max_count)
    |> Enum.map(&direction(ctx, kind, grant, &1))
    |> Enum.flat_map(&orbit(ctx, &1))
  end

  defp orbit(%{draft: d} = ctx, %{chain: :decay, skills: [key]} = dir) do
    blade = Orbit.consumer()

    if (d.style == "hybrid" or blade in d.skills) and key == Orbit.producer() and is_map(ctx.gems[blade]) and
         d.level >= Yap.Calculations.Progression.required(ctx.gems[blade]) do
      combo = %{dir | skills: [key, blade], title: "Dreamer's Wrath · Blade Vortex"}
      if blade in d.skills, do: [combo], else: [combo, dir]
    else
      [dir]
    end
  end

  defp orbit(_, dir), do: [dir]

  defp direction(ctx, :decay, grant, attack) do
    ctx
    |> Granted.direction(grant)
    |> Map.merge(%{
      title: "Dreamer's Wrath · #{attack.name}",
      chain: :decay,
      skills: [attack.key],
      weights: %{decay: 10, attack_speed: 8, chaos_damage: 6, shield_percent: 5, evasion_percent: 4, life_percent: 4},
      play: "Build Decay with #{attack.name}, then trigger an explosion on a living enemy.",
      switch: "Herald of the Dreamer grants both the Herald and Dreamer's Wrath. Neither needs a gem socket."
    })
  end

  defp direction(ctx, :mirage, grant, attack) do
    ctx
    |> Granted.direction(grant)
    |> Map.merge(%{
      title: "#{attack.name} + Mirage Deadeye",
      chain: :mirage,
      skills: [attack.key],
      weights: %{projectile_damage: 10, attack_speed: 6, life_percent: 5, evasion_percent: 5},
      play: "Use #{attack.name} to trigger Mirage Deadeye.",
      switch: "Keep the triggering attack in your own skill row. The Mirage has a separate socket."
    })
  end

  defp direction(ctx, :vortex, %{} = grant, attack) do
    manual = direction(ctx, :vortex, nil, attack)
    Map.merge(manual, %{title: manual.title <> " + Mirage", branch: grant.branch, grant: grant})
  end

  defp direction(%{draft: d}, :vortex, nil, attack) do
    %{
      title: "Blazing Vortex · #{attack.name}",
      chain: :vortex,
      branch: d.ascendancy || if(d.class == "Ranger", do: "Ranger1"),
      skills: [attack.key],
      weights: %{fire_damage: 10, projectile_damage: 8, attack_speed: 6, life_percent: 5, evasion_percent: 5},
      play: "Place a vortex with The Flame of Hope and shoot into it with #{attack.name}.",
      switch: "Stay on the bow for both actions. A copied projectile still needs to hit its target.",
      item: nil,
      mechanic: nil,
      links: []
    }
  end

  def combine(ctx, %{direction: %{composition: %{grant: %{} = action}}, skills: rows}, input, report, cost, primary) do
    combat = Context.build(input, report, rows, ctx.gems, scenario: ctx.draft.scenario)

    case path(action.kind, combat, action.attack) do
      {:ok, chain} ->
        extra = sequence(ctx, action.kind, action.attack, chain, cost, nil)
        {:ok, combine_steps(primary, extra)}

      {:error, reason} ->
        {:error, {:blocked, reason}}
    end
  end

  def combine(_, _, _, _, _, primary), do: {:ok, primary}

  defp combine_steps(nil, extra), do: extra

  defp combine_steps(primary, extra) do
    # A required attack may be a separate action from the original
    # recipe. Keep the actual trigger in the instructions in either case.
    [activate, trigger | finish] = extra.steps
    via = Enum.find_index(primary.steps, &(&1.skill == extra.id))

    actions =
      if is_nil(via) do
        primary.steps ++ [%{trigger | skill: extra.id}]
      else
        List.update_at(primary.steps, via, fn step ->
          %{step | instruction: step.instruction <> " " <> trigger.instruction}
        end)
      end

    combined = [activate | actions] ++ finish
    %{primary | steps: combined, issues: Enum.uniq(primary.issues ++ extra.issues)}
  end

  def verify(ctx, %{direction: %{chain: kind} = dir, skills: rows}, input, report, cost) do
    [attack | _] = Partnerships.core_skills(dir)
    combat = Context.build(input, report, rows, ctx.gems, scenario: ctx.draft.scenario)

    with {:ok, path} <- path(kind, combat, attack),
         {:ok, companion} <- payload(dir, combat, attack) do
      {:ok, sequence(ctx, kind, attack, path, cost, companion)}
    else
      {:error, reason} -> {:error, {:blocked, reason}}
    end
  end

  defp sequence(ctx, kind, attack, path, cost, companion) do
    steps =
      for step <- path.steps, do: %{name: step.skill, skill: step.skill, instruction: step.instruction, links: []}

    issues = for text <- [companion, path.condition, warning(kind)], is_binary(text), do: {:conditional, text}
    %{topic: kind, id: attack, scenario: ctx.draft.scenario, cost: cost, steps: steps, issues: issues}
  end

  # A requested chain and a complementary Herald must both check the
  # actual sockets. The vortex can come from the player's required skills.
  defp path(:decay, combat, attack) do
    with {:ok, path} <- Validation.check(:decay, combat, combat, attack) do
      if attack == Orbit.producer() and Map.has_key?(combat.skills, "BladeVortexPlayer") do
        with {:ok, _} <- Orbit.check(combat) do
          {:ok, %{path | steps: Orbit.steps(path.steps)}}
        end
      else
        {:ok, path}
      end
    end
  end

  defp path(:mirage, combat, attack) do
    case Mirage.target(combat, attack) do
      nil ->
        {:error, "Mirage Deadeye needs a player projectile and a separate, compatible socket."}

      target ->
        steps = [
          %{skill: "Mirage Deadeye", instruction: Mirage.instruction(target)},
          %{skill: target.trigger, instruction: "Fire at the target when the Mirage is ready."}
        ]

        condition =
          if "Ammunition" in combat.gems[attack]["tags"] do
            "Load the crossbow before firing. Combat excludes reload timing."
          end

        {:ok, %{steps: steps, condition: condition}}
    end
  end

  defp path(kind, combat, attack), do: Validation.check(kind, combat, combat, attack)

  defp payload(%{chain: :vortex, grant: _}, combat, attack) do
    case Mirage.target(combat, attack) do
      nil -> {:error, "Mirage Deadeye needs a player projectile and a separate, compatible socket."}
      target -> {:ok, Mirage.instruction(target)}
    end
  end

  defp payload(_, _, _), do: {:ok, nil}

  defp warning(:mirage), do: "Confirm the socketed attack and measure the Mirage’s damage while active."

  defp warning(:decay),
    do: "On a lone boss, use Dreamer's Wrath before the killing blow. Count hits that actually connect."

  defp warning(:vortex), do: "The bow grants Avatar of Fire. Check its actual skill rank and how many copies hit."
end
