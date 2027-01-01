defmodule Yap.Calculations.Combat do
  @moduledoc """
  A paired experiment on verified loadouts at the same level. Keep
  equipment, raw skill scaling and calculation inputs on the server.
  Only the resulting measurements and editable assumptions leave it.
  """
  alias Yap.Calculations.{Character, Loadout}
  alias Yap.Calculations.Combat.{Attack, Damage, Defence, Findings, Output, Pool, Rotations, Settings, Speed, Timeline}
  alias Yap.Calculations.Interactions.{Context, Resources}
  alias Yap.Calculations.Combat.Reservations

  @max_fields Settings.max_fields()

  def compare(before, proposed, mode, params, preferred \\ nil, replay? \\ false)

  def compare(before, proposed, mode, params, preferred, replay?)
      when mode in [:rotation, :sets, :change] and is_map(params) and map_size(params) <= @max_fields do
    shared = mode == :rotation
    left = if shared, do: proposed, else: before

    with true <- supported?(left) and supported?(proposed) and left.level == proposed.level,
         {:ok, primary} <- choose(left, :attack, params["attack"], [preferred]),
         {:ok, alternate} <- alternate(proposed, params, primary, shared, preferred),
         first = Attack.select(left, primary.value),
         second = if(shared, do: first, else: Attack.select(proposed, alternate.value)),
         :ok <- reservation([first, second]),
         fields = Settings.fields(first, second, shared, replay?),
         params = timing(mode, first, params),
         {:ok, values} <- parse(first, fields, params) do
      {a, b} = pair(mode, first, second, values)

      choices = for option <- [primary, alternate], option && option.value, do: option
      entered = if values[:assumed_speed], do: Map.delete(values, :attack_ms), else: values

      {:ok,
       %{
         mode: mode,
         level: left.level,
         left: Map.put(a, :items, changed_items(left, proposed)),
         right: Map.put(b, :items, changed_items(proposed, left)),
         choices: choices,
         recommendations: if(shared and params["recommend"] == "true", do: Rotations.find(first, values)),
         fields: Enum.map(fields, &%{&1 | value: entered[&1.key]}),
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

  def compare(_, _, _, _, _, _), do: {:error, :invalid}

  # A generated guide can be missing a speed roll. The fallback keeps the
  # resource timeline running, but must never become an entered measurement.
  defp parse(%{ctx: %{estimated_rank: true} = ctx, mechanic: mechanic, row: row}, fields, params)
       when not is_nil(row) and mechanic not in [:slam, :thunder] do
    if params["attack_ms"] in [nil, ""] and not Speed.known?(ctx) do
      estimate = Map.put(params, "attack_ms", to_string(Yap.Calculations.Fight.Projection.interval(ctx, row.key)))

      with {:ok, values} <- Settings.parse(fields, estimate) do
        {:ok, Map.put(values, :assumed_speed, true)}
      end
    else
      Settings.parse(fields, params)
    end
  end

  defp parse(_, fields, params), do: Settings.parse(fields, params)

  # With no current attack the only time field belongs to the proposal.
  defp timing(:change, %{row: nil}, %{"other_ms" => ms} = params) when ms not in ["0", ""] do
    Map.put(params, "attack_ms", ms)
  end

  defp timing(_, _, params), do: params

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

  defp pair(:rotation, first, %{mechanic: :viper} = second, values)
       when values.pause_ms > 0 or values.rhythm == "expiry" do
    # A chosen cadence always occupies the right column, including on a
    # character with allies. Compare it to continuous attacks on the left.
    direct = Map.merge(values, %{pause_ms: 0, rhythm: "manual"})
    title = if values[:rhythm] == "expiry", do: "Refresh on expiry", else: "Paced stabs"
    {simulate(first, :full, "Continuous stabs", direct), simulate(second, :full, title, values)}
  end

  defp pair(mode, first, second, values) do
    {simple, label, other} = titles(mode, first, second)
    left = simulate(first, simple, label, values)
    right = simulate(second, :full, other, Settings.right(values, mode == :rotation))

    if mode == :rotation and right.mechanic == :thunder and right.output.charged == 0 do
      {left, %{right | title: "No charged slams"}}
    else
      {left, right}
    end
  end

  defp titles(:sets, left, right), do: {:full, set(left), set(right)}
  defp titles(:change, _, _), do: {:full, "Current", "Proposed"}
  defp titles(:rotation, _, %{mechanic: :decay}), do: {:plain, "Attacks only", "With Dreamer’s Wrath"}
  defp titles(:rotation, _, %{mechanic: :vortex}), do: {:plain, "Direct shots", "With Blazing Vortex"}
  defp titles(:rotation, _, %{mechanic: :thunder}), do: {:plain, "Uncharged slams", "Build and spend Power Charges"}

  defp titles(:rotation, _, %{allies: [_ | _], roster: roster}) do
    label = if Enum.any?(roster, &(not &1.companion)), do: "With minions", else: "With companions"
    {:plain, "Player only", label}
  end

  defp titles(:rotation, _, %{mirage: %{}}), do: {:plain, "Player only", "With Mirage"}

  defp titles(:rotation, _, %{mechanic: :viper} = attack) do
    if Settings.refreshable?(attack) do
      {:refresh, "Refresh poison", "Continuous stabs"}
    else
      {:once, "One attack", "Repeated attacks"}
    end
  end

  defp titles(:rotation, _, %{row: nil}), do: {:plain, "Player", "Full setup"}
  defp titles(:rotation, _, _), do: {:once, "One attack", "Repeated attacks"}

  defp set(%{ctx: ctx}), do: Context.set_name(ctx)

  @doc false
  def simulate(selected, mode, title, values) do
    mode = if mode == :full and values[:strategy] == "direct", do: :plain, else: mode
    mode = if mode == :full and values[:rhythm] == "expiry", do: :refresh, else: mode
    attack = Attack.configure(selected, values, mode)
    damage = Damage.prepare(attack, values)
    resolve(attack, damage, title, values, nil)
  end

  # Vary only the number of attacks before Wrath. At a fixed channel
  # length the weapon, support effects and costs do not change. With
  # limited spending each schedule still needs its own defence replay.
  @doc false
  def wrath_cycles(%{mechanic: :decay} = selected, values, baseline) do
    attack = Attack.configure(selected, values, :full)
    damage = Damage.prepare(attack, values)
    shared = if values.resources == "open", do: baseline.defence

    fn cycle, title ->
      resolve(attack, damage, title, %{values | cycle: cycle}, shared)
    end
  end

  defp resolve(attack, damage, title, values, shared) do
    ctx = attack.ctx
    verified = supported_effect?(attack, damage)
    timeline = Timeline.run(attack, damage, values)
    output = Output.evaluate(attack, damage, timeline, values)
    warning = rank_warning(attack, values)

    budget =
      case get_in(output, [:breakdown, :formation, :budget]) do
        nil ->
          if attack.roster != [] or Context.reserves_spirit?(ctx) do
            Reservations.assess(ctx, values, attack.roster)
          end

        value ->
          value
      end

    missed = attack.use? and attack.mechanic == :thunder and output.charged == 0
    funded = values.resources == "open" or not match?(%{blocked: true}, budget)
    defence = shared || Defence.evaluate(ctx, timeline, values, funded)

    unverified =
      (values[:assumed_speed] == true or
         ((output.blade_contacts > 0 and is_nil(output.blade_damage)) or output.blade_limit or
            Damage.uncertain?(ctx))) || Damage.missing_rolls?(attack, damage, output) ||
        damage.unsupported_links ||
        (damage.viper && damage.viper.unverified > 0)

    %{
      title: title,
      weapon_interval: attack.mechanic in [:thunder, :slam],
      mode: attack.mode,
      set: set(attack),
      weapon: weapon(ctx),
      skill: attack.row && attack.row.name,
      missing_attack: attack.missing_attack,
      links: if(attack.row, do: Enum.map(attack.row.checked.links, &ctx.gems[&1]["name"]), else: []),
      level: if(attack.row && attack.row.main["id"] == "ViperStrikePlayer", do: ctx.viper_rank, else: attack.rank),
      contacts: damage.contacts,
      ceiling: damage.ceiling,
      model: damage.model,
      copies: damage.vortex,
      effect: if(attack.use? and not missed, do: Loadout.payoff(attack.mechanic)),
      mechanic: if(attack.use?, do: attack.mechanic),
      rotation: instruction(attack, damage, values),
      cost: if(attack.cost, do: Resources.describe(attack.cost)),
      flurry_cost: if(damage[:thunder], do: Resources.describe(attack.proof.flurry_cost)),
      siphon_cost: if(damage[:thunder], do: Resources.describe(attack.proof.siphon_cost)),
      setup: if((attack.use? and attack.setup) && damage.vortex, do: Resources.describe(attack.setup)),
      reservations: if(budget, do: budget.spent, else: ctx.cost.base),
      timeline: Map.drop(timeline, [:actions]),
      output: output,
      defence: defence,
      rank_warning: warning,
      issues: issues(attack, damage, timeline, values, output, warning, budget),
      accountable:
        verified and funded and not missed and not is_nil(damage.hit) and is_nil(timeline.stopped) and !unverified
    }
  end

  defp supported_effect?(%{mechanic: :vortex}, damage), do: is_map(damage.vortex)
  defp supported_effect?(%{mechanic: :decay}, damage), do: is_map(damage.decay)
  defp supported_effect?(_, _), do: true

  defp instruction(%{row: nil}, _, _), do: nil
  defp instruction(%{mode: :once, row: row}, _, _), do: "Use #{row.name} once."

  defp instruction(%{use?: true, mechanic: :thunder}, _, _) do
    "Use Tempest Flurry four times without a recovery gap. Consume Shock with Siphoning Strike, then use Falling Thunder."
  end

  defp instruction(%{mode: :refresh}, %{viper: %{} = poison}, _) do
    "Time the next stab for ordinary poison expiry after #{Context.number(poison.duration)} s, or attack a new target."
  end

  defp instruction(%{use?: true, mechanic: :decay}, %{contacts: 0}, _) do
    "No hits connect, so there is no Decay to consume."
  end

  defp instruction(%{use?: true, mechanic: :decay}, damage, values) do
    cycle = if values.cycle == 1, do: "one attack", else: "#{values.cycle} attacks"

    case damage.blades do
      nil ->
        "After #{cycle}, spend the Decay with Dreamer’s Wrath. Each hit adds #{damage.decay.per_hit} Decay."

      b ->
        channel = if b.count == 1, do: "one extraction", else: "up to #{b.count} extractions"

        "Channel after the first throw for #{channel}. Cast Wrath after #{cycle} with Whirling Blades. Each hit adds #{damage.decay.per_hit} Decay."
    end
  end

  defp instruction(%{use?: true}, %{vortex: %{copies: copies}}, values) do
    next = if values[:placement_mode] == "once", do: "Then fire directly.", else: "Replace it when ready."

    hits =
      case copies do
        0 -> "No copies reach the target."
        1 -> "One copy hits the target per interception."
        n -> "#{n} copies reach the target area per interception."
      end

    "Place a vortex, then aim up to three shots into it. #{hits} #{next}"
  end

  defp instruction(%{mode: :full, mechanic: :viper}, _, %{pause_ms: ms}) when ms > 0,
    do: "Wait #{Context.number(ms / 1000)} s after each stab or until a new target arrives."

  defp instruction(%{ms: delay}, damage, _) do
    hits =
      cond do
        damage.ceiling <= 1 -> ""
        damage.contacts == 1 -> " · 1 hit per attack"
        true -> " · #{damage.contacts} hits per attack"
      end

    "Attack every #{Context.number(delay / 1000)} s#{hits}."
  end

  # An explicit effective rank can include bonuses. Keep the entered
  # value and flag it when simulating an earlier character level.
  defp rank_warning(%{mechanic: :decay, use?: true, ctx: ctx}, values),
    do: rank_warning(ctx, "Herald of Chayula", values.herald)

  defp rank_warning(%{mechanic: :viper, ctx: ctx}, _),
    do: rank_warning(ctx, "Viper Strike", ctx.input.viper_level)

  defp rank_warning(_, _), do: nil

  defp rank_warning(ctx, name, rank) when is_integer(rank) and rank > ctx.rank do
    "#{name} rank #{rank} assumes bonuses at level #{ctx.level}. The usual rank is #{ctx.rank}."
  end

  defp rank_warning(_, _, _), do: nil

  defp issues(a, d, t, values, output, warning, budget) do
    ctx = a.ctx
    affected = for {slot, item} <- ctx.input.equipment.items, not is_map_key(ctx.items, slot), do: item.name
    over = a.repeat? and values.contacts > d.ceiling
    unknown = if budget, do: budget.unknown, else: ctx.cost.unknown

    [
      d.reason,
      if(ctx[:projection], do: Yap.Calculations.Fight.Projection.note(ctx)),
      if values[:assumed_speed] do
        "Assuming #{values.attack_ms} ms per attack. Check speed rolls or enter your measured time under Timing and hits."
      end,
      if d.model == :base do
        case ctx.items["main" <> ctx.input.weapon_set] do
          %{id: "unique:" <> _, name: name} when is_map(d.breaker) ->
            "Projected from #{name} with minimum local rolls and no quality."

          _ ->
            "Projected from an unmodified weapon."
        end
      end,
      if(ctx[:opening_cast], do: "This attack comparison skips the opening cast of #{ctx.opening_cast}."),
      if a.mechanic in [:thunder, :slam] do
        "Base weapon interval includes local speed. Conditional bonuses, Rage and random charge effects are excluded."
      end,
      if a.use? and a.mechanic == :thunder do
        "#{output.charges} charges gained · #{output.charged} charged hits in #{output.slams} slams. " <>
          "Count one projectile or the cone, and one shockwave when Shock is consumed."
      end,
      warning,
      a.missing,
      a.condition,
      if(a.use?, do: a.blade_issue),
      if(d.blades && d.blades.proof.cooldown,
        do:
          "Channel only when Blade Vortex is ready. Allow #{Context.number(d.blades.proof.cooldown.seconds)} s of recovery after use."
      ),
      t.stopped,
      if(output.blade_contacts > 0 and is_nil(output.blade_damage) and values[:blade_source] == "weapon",
        do: "Check the dagger ranges and Blade Vortex supports, or enter an observed average."
      ),
      if(output.blade_contacts > 0 and is_nil(output.blade_damage) and values[:blade_source] != "weapon",
        do: "Blade Vortex hits add Decay. Enter their observed damage to include their direct hits."
      ),
      if(output.blade_limit, do: "Only the first 50 active blades contribute orbit hits. Check remaining durability."),
      if(d.blades && (d.blades.hits < values.blade_hits || d.blades.count < values.extract),
        do: "Capped by landed Impales and #{d.blades.proof.max_hits} hits per blade at rank #{d.blades.proof.rank}."
      ),
      if(ctx[:estimated_rank] && a.row && a.row.main["id"] == "ViperStrikePlayer",
        do: "Assumed Viper Strike rank #{a.rank} for this character level."
      ),
      if(a.row && a.row.main["id"] == "ViperStrikePlayer" && is_nil(ctx.viper_rank),
        do: "Attack cost assumes rank #{a.rank} until you enter the rank in Equipment."
      ),
      if(Damage.uncertain?(ctx), do: "Unconfirmed equipment may change damage conversion or which hits qualify."),
      if(Damage.missing_rolls?(a, d, output),
        do: "Check missing rolls and weapon requirements in Equipment before comparing damage."
      ),
      if(over, do: "Using at most #{d.ceiling} contacts per normal attack."),
      if(a.mechanic in [:decay, :vortex] and is_nil(a.proof), do: "The chosen grant rank could not be verified."),
      if(a.use? and a.mechanic == :vortex and is_nil(d.vortex),
        do: "Check the vortex range and timing on this export."
      ),
      if(a.use? and a.mechanic == :vortex and values.distance > 6, do: "The target is beyond the 6 m copy range."),
      if(a.use? and a.mechanic == :vortex and d.vortex != nil and values.distance < d.vortex.minimum,
        do: "Copies must travel at least #{Context.number(d.vortex.minimum)} m before hitting an enemy."
      ),
      if(d.unsupported_links,
        do: "Check linked damage modifiers separately. Timing and cost use the supported attack."
      ),
      if(d.viper && d.viper.unverified > 0, do: "Some support modifiers are outside the Viper Strike estimate."),
      if(budget && budget.blocked, do: budget.issue),
      if(unknown != [], do: "Check variable reservation for #{Enum.join(unknown, ", ")}."),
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
