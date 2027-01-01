defmodule Yap.Calculations.Interactions.Spenders do
  @moduledoc """
  Rebuild the sources of a Glory cycle from the active skills and hands.
  A sword attack can fuel Sandblast without being able to Shock. Only
  an actual Heavy Stun can trigger the Ascendancy's separate disc.
  """
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Combat.Roster
  alias Yap.Calculations.Interactions.{Context, Pairings}
  alias Yap.Calculations.Mechanics.{Checks, Frenzy, Glory, SkillHit}
  alias Yap.Calculations.SkillRole
  alias Yap.Calculations.Synergies.{Hit, Triggers}

  @no_shock ~w(never_shock cannot_inflict_ailments cannot_inflict_elemental_ailments
               active_skill_never_freeze_shock_ignite lightning_damage_cannot_shock)

  def focus(ctx, :equipped) do
    if cycle = find(ctx) do
      %{
        effect: :glory,
        cycle: cycle,
        skills: Enum.map([cycle.builder | payoffs(cycle)], & &1.key),
        extra: [],
        spirit: Roster.allowance(ctx.level)
      }
    end
  end

  def focus(ctx, %{effect: :lead, glory: %{} = target} = request) do
    case find(ctx, target) do
      nil -> %{request | effect: :unavailable}
      cycle -> Map.merge(request, %{effect: :glory, cycle: cycle})
    end
  end

  def focus(_, _), do: nil

  def recipients(cycle), do: for(skill <- [cycle.storm, cycle.disk], skill, do: skill.row)
  defp payoffs(cycle), do: recipients(cycle) ++ List.wrap(cycle.charge[:row])

  def shock_instruction(row), do: shock_instruction(row.key, row.name)

  def shock_instruction("SkillGemChargedSlash", name), do: "Apply Shock with #{name} outside Ready Stance"
  def shock_instruction(_, name), do: "Apply Shock with #{name}"

  def find(ctx, target \\ nil) do
    disk = spender(ctx, "SandblastPlayer", &Glory.sandblast/1)
    storm = spender(ctx, "ShockAndAwePlayer", &Glory.storm/1)

    if disk || storm do
      options =
        for row <- Context.ordered_skills(ctx),
            is_nil(target) or target.builder == row.key,
            gem = ctx.gems[row.key],
            proof = Glory.builder(row.key, gem, ctx.input.scaling[gem["id"]]),
            hits = builder_hits(ctx, row),
            original = Enum.find(ctx.input.skills, &(&1.id == gem["id"])),
            cycle = %{
              builder: row,
              disk: disk,
              storm: if(storm && shocks?(ctx, row, hits), do: storm),
              charge: if(disk, do: charge(ctx, row, target))
            },
            matches?(target, cycle),
            do: {cycle, original, proof}

      # Prefer one opener that can charge both skills. Ties follow the
      # author's row order. No passive, bolt or disc can fund itself.
      case Enum.max_by(options, fn {cycle, _, _} -> length(payoffs(cycle)) end, fn -> nil end) do
        nil -> nil
        {cycle, original, proof} -> Map.put(cycle, :dunes, dunes(ctx, cycle, original, proof))
      end
    end
  end

  defp matches?(nil, cycle), do: not is_nil(cycle.storm) or not is_nil(cycle.disk)

  defp matches?(target, cycle) do
    target.disk == (cycle.disk && cycle.disk.row.key) and target.storm == (cycle.storm && cycle.storm.row.key) and
      target[:charge][:skill] == cycle.charge[:row][:key]
  end

  defp builder_hits(ctx, row) do
    with :ok <- Pairings.usable(ctx, row),
         :ok <- Pairings.attack(ctx, row),
         true <- Triggers.melee?(row.checked.stats),
         hits = Context.fitted_hits(ctx, row),
         true <- Enum.all?(hits, fn {_, types} -> types != [] end) do
      hits
    else
      _ -> nil
    end
  end

  # A first-use check does not need a Glory spender. The same charge
  # source can be available several levels before Sandblast unlocks.
  def charge_source(ctx, skill) do
    with %{id: item} <- ctx.items["off" <> ctx.input.weapon_set],
         %{} = builder <- ctx.skills["EngagePlayer"],
         [_ | _] <- builder_hits(ctx, builder),
         %{} <- charge(ctx, builder, %{charge: %{item: item, skill: skill}}) do
      builder
    else
      _ -> nil
    end
  end

  # A passive redirect or a support can break a verified link. Never
  # let an item in the other hand or in the guide stand in for this one.
  defp charge(_, _, %{charge: nil}), do: nil

  defp charge(ctx, %{main: %{"id" => "EngagePlayer"}} = builder, target) do
    with %{reviewed: true, id: id, flags: flags} <- ctx.items["off" <> ctx.input.weapon_set],
         true <- :offhand_engage in flags and (is_nil(target) or target.charge.item == id),
         # A second Greentusk changes whether Parried is removed. The
         # measured two-hit cycle only applies to the off-hand version.
         false <- match?(%{id: ^id}, ctx.items["main" <> ctx.input.weapon_set]),
         [] <- Triggers.charge(ctx, :frenzy),
         false <- builder.checked.stats["skill_cannot_generate_frenzy_charges"] == 1,
         false <- builder.checked.stats["base_cannot_apply_parried"] == 1,
         %{produces: [:frenzy_charges]} <- charge_action(ctx, builder),
         amount when amount in 1..3 <- Frenzy.charges(builder.main, builder.rank),
         capacity when capacity > 0 <- 3 + Context.stat(ctx, :frenzy_capacity),
         duration when duration > 0 <-
           150 * (100 + Context.stat(ctx, :charge_duration) + Context.stat(ctx, :frenzy_duration)) do
      Enum.find_value(Context.ordered_skills(ctx), fn row ->
        with true <- is_nil(target) or target.charge.skill == row.key,
             %{consumes: [:frenzy_charges], produces: [event | _], modifies: effects} <- charge_action(ctx, row),
             :ok <- Pairings.usable(ctx, row),
             true <- Triggers.melee?(row.checked.stats),
             false <- row.checked.stats["cannot_consume_power_frenzy_endurance_charges"] == 1,
             true <-
               SkillRole.available_attack?(
                 row.effects,
                 ctx.items["main" <> ctx.input.weapon_set],
                 ctx.totals,
                 row.checked.stats,
                 event
               ),
             nil <- Validation.hit_blocker(ctx, row),
             true <- Context.damaging?(ctx, row) do
          %{
            row: row,
            event: event,
            effects: effects,
            amount: min(amount, capacity),
            capacity: capacity,
            parried_bonus: Map.get(ctx.totals, :parried_duration_ms, 0) + Context.stat(ctx, :parried_duration_ms),
            parried_duration: Context.stat(ctx, :parried_duration),
            duration: duration
          }
        else
          _ -> nil
        end
      end)
    else
      _ -> nil
    end
  end

  defp charge(_, _, _), do: nil

  defp charge_action(ctx, row) do
    gem = ctx.gems[row.key]
    Frenzy.action(row.key, gem, ctx.input.scaling[gem["id"]])
  end

  defp spender(ctx, id, check) do
    with %{} = row <- ctx.skills[id],
         :ok <- Validation.skill(ctx, row),
         true <- row.checked.stats["supported_skill_is_triggered"] != 1,
         true <- Checks.socket?(ctx.gems[row.key], row.effects),
         %{} = proof <- check.(row.effects),
         true <- Context.damaging?(ctx, %{row | effects: [proof.hit]}),
         duration when duration > 0 <- round(proof.duration * Context.duration(ctx, row, :skill_duration)),
         cost when cost > 0 <- round(proof.cost * Context.multiplier(row, :glory_cost)) do
      Map.merge(proof, %{row: row, duration: duration, cost: cost})
    else
      _ -> nil
    end
  end

  # Unlike an unassisted opener, an equipped weapon or Ascendancy can
  # supply Shock to a melee attack that has no intrinsic conversion.
  defp shocks?(ctx, row, hits) do
    flags = %{
      storm_lord: Hit.storm_lord?(ctx.input.passives),
      all_damage_can_shock: Hit.all_damage_can_shock?(ctx.input.passives)
    }

    hit = SkillHit.linked(row.effects, row.checked.stats)

    not Enum.any?(@no_shock, &(row.checked.stats[&1] == 1)) and
      Enum.all?(hits, fn {totals, types} -> SkillHit.shock?(hit, types, Map.merge(totals, flags)) end)
  end

  defp dunes(ctx, %{disk: disk, builder: row}, original, proof) do
    with true <- disk != nil and :stunning_hit in proof.produces,
         false <- Context.has?(ctx, :no_immobilise) or ctx.report.totals[:no_immobilise] == 1,
         false <- row.checked.stats["cannot_stun"] == 1,
         true <- Glory.granted?(ctx.input.passives[Glory.socket()]),
         %{} = source <- Context.source(ctx, "SandDiskPlayer"),
         %{} = dunes <- Glory.dunes(source),
         [_ | _] <- SkillRole.player_hits(%{ctx.input | skills: [original]}, ctx.totals, :heavy_stun),
         duration when duration > 0 <- round(dunes.duration * Context.duration(ctx, nil, :skill_duration)) do
      %{dunes | duration: duration}
    else
      _ -> nil
    end
  end
end
