defmodule Yap.Calculations.Combat.Settings do
  @moduledoc """
  Only fields meaningful for this comparison are interpreted. Conditions
  are shared between the two runs. Socket choices may differ between sets.
  """
  alias Yap.Calculations.Combat.{Damage, Pool, Roster, Thunder, VirulentBurst}
  alias Yap.Calculations.Interactions.Context

  @encounters [{"Boss without adds", "boss"}, {"Fresh pack targets", "packs"}]
  @types [{"Physical", "physical"}, {"Fire", "fire"}, {"Cold", "cold"}, {"Lightning", "lightning"}, {"Chaos", "chaos"}]
  @preferences [
    {"Sustained damage", "sustain"},
    {"First 3 seconds", "opening"},
    {"Fewer actions", "simple"},
    {"Survive a hit", "survival"}
  ]
  @modes [{"Assume costs are paid", "open"}, {"Limit spending", "limited"}]

  @observations [
                  strategy: :other_strategy,
                  cycle: :other_cycle,
                  hit_left: :hit_right,
                  contacts: :other_contacts,
                  clone: :other_clone,
                  ally: :other_ally,
                  reserved: :other_reserved,
                  vortex: :other_vortex,
                  placement: :other_placement,
                  copies: :other_copies,
                  placement_mode: :other_placement_mode,
                  pause_ms: :other_pause_ms,
                  rhythm: :other_rhythm,
                  dash_burst: :other_dash_burst,
                  empowered: :other_empowered,
                  burst_hand: :other_burst_hand,
                  extract: :other_extract,
                  blade_hits: :other_blade_hits,
                  blade_source: :other_blade_source,
                  blade_ms: :other_blade_ms,
                  blade_hit: :other_blade_hit,
                  blade_mana: :other_blade_mana,
                  blade_life: :other_blade_life
                ] ++ Roster.sides()

  # Two independently measured setups, each with up to nine socket rows
  # plus granted companions. LiveView also sends unused-field markers.
  @max_fields 144
  def max_fields, do: @max_fields
  def observations, do: @observations

  # A rotation reuses one setup. For two setups never carry a left
  # measurement into a missing or unmeasured right field.
  def right(values, true), do: values

  def right(values, false) do
    inputs =
      for {left, right} <- @observations, reduce: values do
        acc ->
          case Map.fetch(values, right) do
            :error -> Map.delete(acc, left)
            {:ok, value} -> Map.put(acc, left, value)
          end
      end

    case values[:other_ms] do
      ms when is_integer(ms) and ms > 0 -> Map.put(inputs, :attack_ms, ms)
      _ -> inputs
    end
  end

  # Verified speed changes can put a replay outside the range of
  # manually entered observations in either direction.
  @replay_interval 50..30_000
  def replay_interval, do: @replay_interval

  def fields(left, right, shared?, replay? \\ false) do
    interval = if replay?, do: @replay_interval, else: 100..5000
    attacks = [left, right]
    roles = Enum.map(attacks, & &1.mechanic)
    attacks? = Enum.any?(attacks, & &1.row)
    decay = :decay in roles
    vortex = :vortex in roles
    lead = if left.row, do: left, else: right
    summoned = Enum.any?(attacks, &(Map.get(&1, :roster, []) != []))
    goals = if summoned, do: List.insert_at(@preferences, 1, {"Player and ally damage", "combined"}), else: @preferences
    allies = Enum.any?(attacks, &(&1.allies != []))
    used = Enum.map(attacks, & &1.ctx)
    ghost = Enum.any?(used, & &1.skills["GhostDancePlayer"])
    chaos = Enum.any?(used, &(&1.stats["physical_hit_and_dot_damage_%_taken_as_chaos"] != nil))

    left_hit = if shared?, do: "Observed damage per hit", else: "Left · observed damage per hit"
    left_ally = if shared?, do: "Combined ally damage/s while active", else: "Left · ally damage/s"
    clone = if shared?, do: "Mirage damage/s while active", else: "Left · Mirage damage/s"
    reserved = if shared?, do: "Reserved Life", else: "Left · reserved Life"
    contacts = if shared?, do: "Hits per multi-hit attack", else: "Left · hits per multi-hit attack"

    controls = [
      {true,
       [
         menu(:scenario, "Encounter", @encounters, "boss", :main),
         menu(:goal, "What matters most", goals, "sustain", :main),
         menu(:type, "Incoming hit", @types, "physical", :main),
         n(:hit, "Damage before mitigation", 600, 1..1_000_000, :main),
         n(:interval, "Seconds between hits", 2, 1..30, :defence),
         n(:accuracy, "Enemy accuracy", 500, 1..100_000, :defence),
         n(:recovery, "Life regenerated per second", 0, 0..99_999, :defence),
         n(:resist, "Other elemental resistance (%)", 0, -200..200, :defence),
         n(:chaos, "Other chaos resistance (%)", 0, -200..200, :defence),
         menu(:resources, "Resource model", @modes, "open", :resources),
         n(:mana, "Available Mana", 1000, 0..999_999, :resources),
         n(:regen, "Mana recovered per second", 20, 0..99_999, :resources)
       ]},
      {true, reservation(left.ctx, :reserved, reserved)},
      {not shared?, reservation(right.ctx, :other_reserved, "Right · reserved Life")},
      {ghost, [n(:shrouds, "Starting Ghost Shrouds", 0, 0..3, :defence)]},
      {attacks?, [timing(:attack_ms, lead, interval)]},
      {attacks? or summoned,
       [
         n(:target_armour, "Enemy armour", 0, 0..1_000_000, :enemy),
         n(:target_elemental, "Enemy elemental resistance (%)", 0, -200..90, :enemy),
         n(:target_chaos, "Enemy chaos resistance (%)", 0, -200..90, :enemy)
       ]},
      {not shared? && left.row && right.row, [timing(:other_ms, right, interval, left)]},
      {:thunder in roles, [n(:shock_ms, "Shock duration on the final strike (0 if it fails)", 8000, 0..30_000, :play)]},
      {not shared? and left.mechanic in [:decay, :vortex, :thunder], [strategy(:strategy, "Left · actions")]},
      {not shared? and right.mechanic in [:decay, :vortex, :thunder], [strategy(:other_strategy, "Right · actions")]},
      {left.repeat?, [n(:contacts, contacts, 1, 0..50, :play)]},
      {not shared? and right.repeat?, [n(:other_contacts, "Right · hits per multi-hit attack", 1, 0..50, :play)]},
      {refreshable?(left), [rhythm(:rhythm, if(shared?, do: "Stab timing", else: "Left · stab timing"))]},
      {not shared? and refreshable?(right), [rhythm(:other_rhythm, "Right · stab timing")]},
      {left.mechanic == :viper,
       [
         n(
           :pause_ms,
           if(shared?, do: "Pause after a stab (ms)", else: "Left · pause after a stab (ms)"),
           0,
           0..30000,
           :play
         )
       ]},
      {not shared? and right.mechanic == :viper,
       [n(:other_pause_ms, "Right · pause after a stab (ms)", 0, 0..30000, :play)]},
      {true, observations(VirulentBurst.fields(left), :play, if(shared?, do: :rotation, else: :left))},
      {not shared?, observations(VirulentBurst.fields(right), :play, :right)},
      {left.mechanic == :decay,
       [
         n(
           :cycle,
           if(shared?, do: "Attacks before Dreamer’s Wrath", else: "Left · attacks before Wrath"),
           3,
           1..50,
           :play
         )
       ]},
      {not shared? and right.mechanic == :decay, [n(:other_cycle, "Right · attacks before Wrath", 3, 1..50, :play)]},
      {decay,
       [
         n(:herald, "Herald of Chayula rank", right.ctx.rank, 1..20, :play),
         n(:decay_cap, "Assumed Decay cap", 0, 0..99_999_999, :play),
         n(:deadline, "First burst within (seconds)", 5, 1..30, :play)
       ]},
      {left[:blades], blade_fields(if(shared?, do: :rotation, else: :left))},
      {not shared? and right[:blades], blade_fields(:right)},
      {left.mechanic == :vortex, vortex_fields(if(shared?, do: :rotation, else: :left))},
      {not shared? and right.mechanic == :vortex, vortex_fields(:right)},
      {vortex, [n(:distance, "Metres from vortex to target", 2, 0..30, :play)]},
      {left.mirage, [n(:clone, clone, 0, 0..99_999_999, :allies)]},
      {not shared? and right.mirage, [n(:other_clone, "Right · Mirage damage/s", 0, 0..99_999_999, :allies)]},
      {left.allies != [], [n(:ally, left_ally, 0, 0..99_999_999, :allies)]},
      {not shared? and right.allies != [], [n(:other_ally, "Right · ally damage/s", 0, 0..99_999_999, :allies)]},
      {allies, [n(:uptime, "Seconds in observed rate", 30, 0..30, :allies)]},
      {true, formation(left, if(shared?, do: :rotation, else: :left))},
      {not shared?, formation(right, :right)},
      {attacks?, [n(:start, "Seconds before acting", 0, 0..10, :play)]},
      {observable?(left), [n(:hit_left, left_hit, 0, 0..99_999_999, :play)]},
      {not shared? and observable?(right), [n(:hit_right, "Right · observed damage per hit", 0, 0..99_999_999, :play)]}
    ]

    for {show, fields} <- controls, show, field <- fields, do: Map.put_new(field, :help, help(field.key, chaos))
  end

  defp formation(%{roster: roster, ctx: ctx}, side) do
    group = if roster == [], do: :resources, else: :formation
    observations(Roster.fields(ctx, roster, Roster.allowance(ctx.level)), group, side)
  end

  defp formation(_, _), do: []

  defp observations(fields, group, side) do
    fields
    |> Enum.map(&Map.merge(&1, %{group: group, options: nil, value: &1.default}))
    |> sided(side)
  end

  defp timing(key, attack, interval, left \\ nil) do
    weapon = attack.mechanic in [:thunder, :slam]
    distinct = left && (weapon or left.mechanic in [:thunder, :slam])

    cond do
      weapon ->
        prefix = if key == :other_ms, do: "Right · ", else: ""

        n(key, prefix <> "Base weapon interval (ms)", Thunder.interval(attack.ctx), interval, :play)
        |> Map.put(:help, "Use the weapon’s own attack interval. Skill and character speed apply separately.")

      distinct ->
        n(key, "Right · ms per attack", 500, interval, :play)
        |> Map.put(:help, help(:attack_ms, false))

      key == :other_ms ->
        n(key, "Right · ms per attack (0 to match)", 0, 0..interval.last, :play)
        |> Map.put(:minimum, interval.first)

      true ->
        n(key, "Milliseconds per attack", 500, interval, :play)
    end
  end

  def refreshable?(%{mechanic: :viper, ctx: %{report: %{viper: %{status: :calculated, limit: 1} = viper}}} = attack) do
    not viper.provisional and not Damage.missing_rolls?(attack) and not Damage.uncertain?(attack.ctx) and
      viper.duration > 0 and Enum.any?(viper.hands, &(&1.stab.eligible > 0))
  end

  def refreshable?(_), do: false

  defp strategy(key, label) do
    menu(key, label, [{"Full rotation", "rotation"}, {"Attack only", "direct"}], "rotation", :play)
  end

  defp rhythm(key, label) do
    menu(key, label, [{"Use the pause below", "manual"}, {"Refresh on expiry", "expiry"}], "manual", :play)
  end

  defp blade_fields(side) do
    [
      n(:extract, "Blades to extract per channel", 1, 0..20, :blades),
      n(:blade_ms, "Milliseconds per extraction", 500, 100..5000, :blades),
      n(:blade_hits, "Connected hits per orbiting blade", 1, 0..20, :blades),
      menu(
        :blade_source,
        "Blade Vortex damage",
        [{"Observed average", "observed"}, {"Dagger ranges · ordinary blades", "weapon"}],
        "observed",
        :blades
      ),
      n(:blade_hit, "Observed Blade Vortex damage per hit", 0, 0..99_999_999, :blades),
      n(:blade_mana, "Mana per extraction", 0, 0..999_999, :blades),
      n(:blade_life, "Life per extraction", 0, 0..999_999, :blades)
    ]
    |> sided(side)
  end

  # The target distance is a shared condition. Rank and placement belong
  # to the bow, and connected copies are measured on that setup.
  defp vortex_fields(side) do
    fields = [
      n(:vortex, "Blazing Vortex rank on bow", 1, 1..20, :play),
      n(:placement, "Milliseconds to place a vortex", 600, 100..5000, :play),
      menu(
        :placement_mode,
        "Vortex placements",
        [{"Replace when ready", "repeat"}, {"Opening only", "once"}],
        "repeat",
        :play
      ),
      n(:copies, "Copies hitting per interception", 1, 0..20, :play)
    ]

    sided(fields, side)
  end

  defp sided(fields, side) do
    for field <- fields do
      case side do
        :rotation -> field
        :left -> %{field | label: "Left · " <> field.label}
        :right -> %{field | key: Keyword.fetch!(@observations, field.key), label: "Right · " <> field.label}
      end
    end
  end

  defp reservation(%{cost: %{life: []}}, _, _), do: []

  defp reservation(ctx, key, label) do
    maximum = Pool.available_life(ctx) - 1
    [n(key, label, 0, 0..maximum, :defence)]
  end

  defp observable?(%{row: nil}), do: false
  defp observable?(%{mechanic: type}) when type in [:thunder, :slam], do: false
  defp observable?(%{row: row}), do: row.main["id"] != "ViperStrikePlayer"

  defp help(key, _) when key in [:dash_burst, :other_dash_burst],
    do: "One Virulent Burst on the first stab per target. Include only if you dash and connect."

  defp help(key, _) when key in [:empowered, :other_empowered],
    do: "Count only confirmed follow-ups. A dash and an empowered hit trigger a single burst."

  defp help(:shock_ms, _), do: "Milliseconds. Siphoning Strike must hit the same enemy before Shock ends."

  defp help(key, _) when key in [:contacts, :other_contacts],
    do: "Use observed hits on one enemy. Exclude Shades and missed knives."

  defp help(key, _) when key in [:hit_left, :hit_right],
    do: "Optional average after mitigation on this enemy. Zero uses weapon ranges."

  defp help(key, _) when key in [:copies, :other_copies],
    do: "Per projectile caught. Only one copy per ring can hit the same enemy. Distance still limits contact."

  defp help(:attack_ms, _), do: "Time between attacks after speed modifiers. 500 ms means two per second."
  defp help(:deadline, _), do: "Sets how long Find rotations may wait for the first explosion."
  defp help(:decay_cap, _), do: "No confirmed cap. Zero leaves storage uncapped in this example."

  defp help(key, _) when key in [:extract, :other_extract],
    do:
      "Assume one Impale per counted knife on the first throw. Enter a lower limit if fewer can be extracted. Zero skips the channel."

  defp help(key, _) when key in [:blade_ms, :other_blade_ms], do: "Include time to start and stop channelling."

  defp help(key, _) when key in [:blade_hits, :other_blade_hits],
    do: "One contact per orbit until this many hits or the blade limit."

  defp help(key, _) when key in [:blade_hit, :other_blade_hit],
    do: "For Observed average only. Include extraction and blade hits after mitigation. Zero leaves them unpriced."

  defp help(key, _) when key in [:blade_mana, :other_blade_mana],
    do: "Enter measured costs for Limit spending. Both zero means unknown."

  defp help(:other_ms, _), do: "Enter the time in milliseconds, or zero to match the left attack."
  defp help(:resist, _), do: "Include penalties and bonuses outside tracked gear and passives."
  defp help(:chaos, true), do: "Before doubling. Chayula’s Gift moves part of a physical hit to chaos."
  defp help(:mana, _), do: "Used only when limiting spending. Include mana available for incoming hits."

  defp help(key, _) when key in [:reserved, :other_reserved],
    do: "Enter Life reserved by skills only. Passive reservations are included automatically."

  defp help(:regen, _), do: "Before Mind Over Matter."

  defp help(key, _) when key in [:clone, :other_clone],
    do: "Observed after mitigation with the separate socket installed. Zero leaves it unmeasured."

  defp help(key, _) when key in [:ally, :other_ally],
    do: "Observed after mitigation. Overrides individual ally attacks. Use zero for the calculated breakdown."

  defp help(_, _), do: nil

  defp menu(key, label, options, value, group),
    do: %{key: key, label: label, options: options, value: value, group: group}

  defp n(key, label, value, range, group),
    do: Map.merge(Context.field(key, label, value, range), %{group: group, options: nil, value: value})

  def parse(fields, params) do
    Enum.reduce_while(fields, {:ok, %{}}, fn field, {:ok, values} ->
      case parse_field(field, Map.get(params, to_string(field.key), to_string(field.value))) do
        nil -> {:halt, {:error, {:field, field.label}}}
        value -> {:cont, {:ok, Map.put(values, field.key, value)}}
      end
    end)
  end

  defp parse_field(%{key: :goal} = field, {:prefer, goal, fallback}) do
    parse_field(field, goal) || parse_field(field, fallback)
  end

  defp parse_field(%{options: opts}, choice) when is_list(opts) do
    if List.keymember?(opts, choice, 1), do: choice
  end

  # Switching from a shared interval to a pair of different measurements
  # can restore a saved "same as left". Start with the right weapon instead.
  defp parse_field(%{key: :other_ms, min: min, value: default}, token) when min > 0 and token in ["0", ""], do: default

  defp parse_field(%{key: key}, "")
       when key in [:hit_left, :hit_right, :other_ms, :ally, :other_ally, :clone, :other_clone], do: 0

  defp parse_field(field, value) when is_binary(value) and byte_size(value) <= 9 do
    case Integer.parse(value) do
      {n, ""} when n >= field.min and n <= field.max ->
        if n == 0 or n >= Map.get(field, :minimum, field.min), do: n

      _ ->
        nil
    end
  end

  defp parse_field(_, _), do: nil
end
