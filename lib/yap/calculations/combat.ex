defmodule Yap.Calculations.Combat do
  @moduledoc """
  A paired experiment on verified loadouts at the same level. Keep
  equipment, raw skill scaling and calculation inputs on the server.
  Only the resulting measurements and editable assumptions leave it.
  """
  alias Yap.Calculations.{Character, Loadout}
  alias Yap.Calculations.Combat.{Attack, Damage, Defence, Findings, Output, Pool, Settings, Timeline}
  alias Yap.Calculations.Interactions.{Context, Resources}

  def compare(before, proposed, mode, params, preferred \\ nil)

  def compare(before, proposed, mode, params, preferred)
      when mode in [:rotation, :sets, :change] and is_map(params) and map_size(params) <= 64 do
    shared = mode == :rotation
    left = if shared, do: proposed, else: before

    with true <- supported?(left) and supported?(proposed) and left.level == proposed.level,
         {:ok, primary} <- choose(left, :attack, params["attack"], [preferred]),
         {:ok, alternate} <- alternate(proposed, params, primary, shared, preferred),
         first = Attack.select(left, primary.value),
         second = if(shared, do: first, else: Attack.select(proposed, alternate.value)),
         :ok <- reservation([first, second]),
         fields = Settings.fields(first, second, shared),
         {:ok, values} <- Settings.parse(fields, params) do
      {simple, label, other} = titles(mode, first, second)
      a = run(first, simple, label, values)
      b = run(second, :full, other, Settings.right(values, shared))
      choices = for option <- [primary, alternate], option && option.value, do: option

      {:ok,
       %{
         mode: mode,
         level: left.level,
         left: Map.put(a, :items, changed_items(left, proposed)),
         right: Map.put(b, :items, changed_items(proposed, left)),
         choices: choices,
         fields: Enum.map(fields, &%{&1 | value: values[&1.key]}),
         summary: Findings.summary(a, b, values, choices),
         notes: Findings.notes(a, b, values, shared),
         goal: values.goal,
         scenario: values.scenario
       }}
    else
      false -> {:error, :unavailable}
      {:error, _} = error -> error
    end
  end

  def compare(_, _, _, _, _), do: {:error, :invalid}

  defp supported?(ctx), do: Character.supported?(ctx.input) and is_map(ctx.report.ratings)

  defp choose(ctx, field, value, preferred) do
    options = Attack.options(ctx, List.first(preferred))
    default = Enum.find(preferred, &List.keymember?(options, &1, 1))
    key = value || default || (List.first(options) && elem(hd(options), 1))

    if (is_nil(key) and options == []) or List.keymember?(options, key, 1) do
      {:ok, %{key: field, value: key, options: options}}
    else
      {:error, {:field, "Player attack"}}
    end
  end

  defp alternate(_, _, _, true, _), do: {:ok, nil}

  defp alternate(ctx, params, primary, false, preferred) do
    choose(ctx, :other, params["other"], [preferred, primary.value])
  end

  defp weapon(ctx) do
    for(hand <- ~w(main off), slot = hand <> ctx.input.weapon_set, item = ctx.items[slot], do: name(ctx, slot, item))
    |> case do
      [] -> nil
      hands -> Enum.join(hands, " + ")
    end
  end

  defp changed_items(ctx, other) do
    for {slot, item} <- Enum.sort(ctx.items),
        slot not in ["main" <> ctx.input.weapon_set, "off" <> ctx.input.weapon_set],
        item != other.items[slot],
        do: name(ctx, slot, item)
  end

  defp name(ctx, slot, item) do
    case get_in(ctx, [:labels, slot]) do
      nil -> item.name
      label -> "#{item.name} · #{label}"
    end
  end

  defp reservation(sides) do
    if Enum.any?(sides, &(Pool.available_life(&1.ctx) <= 0)) do
      {:error, :life_reserved}
    else
      :ok
    end
  end

  defp titles(:sets, left, right), do: {:full, set(left), set(right)}
  defp titles(:change, _, _), do: {:full, "Current", "Proposed"}
  defp titles(:rotation, _, %{mechanic: :decay}), do: {:plain, "Attacks only", "With Dreamer’s Wrath"}
  defp titles(:rotation, _, %{mechanic: :vortex}), do: {:plain, "Direct shots", "With Blazing Vortex"}
  defp titles(:rotation, _, %{allies: [_ | _]}), do: {:plain, "Player only", "With companions"}
  defp titles(:rotation, _, %{mirage: %{}}), do: {:plain, "Player only", "With Mirage"}

  defp titles(
         :rotation,
         _,
         %{mechanic: :viper, ctx: %{report: %{viper: %{status: :calculated, limit: 1} = viper}}} = attack
       ) do
    if not viper.provisional and not Damage.missing_rolls?(attack) and not Damage.uncertain?(attack.ctx) and
         viper.duration > 0 and Enum.any?(viper.hands, &(&1.stab.eligible > 0)) do
      {:refresh, "Refresh poison", "Continuous stabs"}
    else
      {:once, "One attack", "Repeated attacks"}
    end
  end

  defp titles(:rotation, _, %{row: nil}), do: {:plain, "Player", "Full setup"}
  defp titles(:rotation, _, _), do: {:once, "One attack", "Repeated attacks"}

  defp set(%{ctx: %{input: %{weapon_set: id}}}), do: "Set " <> %{"1" => "I", "2" => "II", "3" => "III"}[id]

  defp run(selected, mode, title, values) do
    attack = Attack.configure(selected, values, mode)
    ctx = attack.ctx
    damage = Damage.prepare(attack, values)
    verified = supported_effect?(attack, damage)
    timeline = Timeline.run(attack, damage, values)
    output = Output.evaluate(attack, damage, timeline, values)
    defence = Defence.evaluate(ctx, timeline, values)

    unverified =
      Damage.uncertain?(ctx) || Damage.missing_rolls?(attack) ||
        (damage.model == :weapon && attack.row.links != []) ||
        (damage.viper && damage.viper.unverified > 0)

    %{
      title: title,
      mode: mode,
      set: set(attack),
      weapon: weapon(ctx),
      skill: attack.row && attack.row.name,
      level: if(attack.row && attack.row.main["id"] == "ViperStrikePlayer", do: ctx.viper_rank, else: attack.rank),
      contacts: damage.contacts,
      ceiling: damage.ceiling,
      model: damage.model,
      copies: damage.vortex,
      effect: if(attack.use?, do: Loadout.payoff(attack.mechanic)),
      mechanic: if(attack.use?, do: attack.mechanic),
      rotation: instruction(attack, damage, values),
      cost: if(attack.cost, do: Resources.describe(attack.cost)),
      setup: if((attack.use? and attack.setup) && damage.vortex, do: Resources.describe(attack.setup)),
      reservations: ctx.cost.base,
      timeline: Map.drop(timeline, [:actions]),
      output: output,
      defence: defence,
      issues: issues(attack, damage, timeline, values),
      accountable: verified and not is_nil(damage.hit) and is_nil(timeline.stopped) and !unverified
    }
  end

  defp supported_effect?(%{mechanic: :vortex}, damage), do: is_map(damage.vortex)
  defp supported_effect?(%{mechanic: :decay}, damage), do: is_map(damage.decay)
  defp supported_effect?(_, _), do: true

  defp instruction(%{row: nil}, _, _), do: nil
  defp instruction(%{mode: :once, row: row}, _, _), do: "Use #{row.name} once."

  defp instruction(%{mode: :refresh}, %{viper: %{} = poison}, _) do
    "Time the next stab for ordinary poison expiry after #{Context.number(poison.duration)} s, or attack a new target."
  end

  defp instruction(%{use?: true, mechanic: :decay}, %{contacts: 0}, _) do
    "No hits connect, so there is no Decay to consume."
  end

  defp instruction(%{use?: true, mechanic: :decay}, damage, values) do
    cycle = if values.cycle == 1, do: "one attack", else: "#{values.cycle} attacks"
    "After #{cycle}, spend the Decay with Dreamer’s Wrath. Each hit adds #{damage.decay.per_hit} Decay."
  end

  defp instruction(%{use?: true}, %{vortex: %{cap: cap, copies: copies}}, _) do
    "Place a vortex, then aim up to three shots into it. #{copies} of up to #{cap} copies connect per interception."
  end

  defp instruction(%{ms: delay}, damage, _) do
    hits =
      cond do
        damage.ceiling <= 1 -> ""
        damage.contacts == 1 -> " · 1 hit per attack"
        true -> " · #{damage.contacts} hits per attack"
      end

    "Attack every #{Context.number(delay / 1000)} s#{hits}."
  end

  defp issues(a, d, t, values) do
    ctx = a.ctx
    affected = for {slot, item} <- ctx.input.equipment.items, not is_map_key(ctx.items, slot), do: item.name
    over = a.repeat? and values.contacts > d.ceiling

    [
      d.reason,
      a.missing,
      a.condition,
      t.stopped,
      if(ctx[:estimated_rank] && a.row && a.row.main["id"] == "ViperStrikePlayer",
        do: "Assumed Viper Strike rank #{a.rank} for this character level."
      ),
      if(a.row && a.row.main["id"] == "ViperStrikePlayer" && is_nil(ctx.viper_rank),
        do: "Attack cost assumes rank #{a.rank} until you enter the rank in Equipment."
      ),
      if(Damage.uncertain?(ctx), do: "Unconfirmed equipment may change damage conversion or which hits qualify."),
      if(Damage.missing_rolls?(a), do: "Missing attributes can change active weapons or poison. Check Equipment."),
      if(over, do: "Using at most #{d.ceiling} contacts per normal attack."),
      if(a.mechanic in [:decay, :vortex] and is_nil(a.proof), do: "The chosen grant rank could not be verified."),
      if(a.use? and a.mechanic == :vortex and is_nil(d.vortex),
        do: "Check the vortex range and timing on this export."
      ),
      if(a.use? and a.mechanic == :vortex and values.distance > 6, do: "The target is beyond the 6 m copy range."),
      if(a.row && a.row.links != [] && d.model == :weapon,
        do: "Check linked damage modifiers separately. Timing and cost use the supported attack."
      ),
      if(d.viper && d.viper.unverified > 0, do: "Some support modifiers are outside the Viper Strike estimate."),
      if(ctx.cost.unknown != [], do: "Check variable reservation for #{Enum.join(ctx.cost.unknown, ", ")}."),
      if(ctx.cost.life != [], do: "Check the Life reservation for #{Enum.join(ctx.cost.life, ", ")}."),
      if(affected != [], do: "Inactive or uncertain gear · #{Enum.join(Enum.sort(affected), ", ")}."),
      if(ctx.skills["GhostDancePlayer"] && ctx.report.blockers[:reservation],
        do: "Ghost Dance needs a working reservation."
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end
end
