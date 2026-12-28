defmodule Yap.Calculations.Combat.Settings do
  @moduledoc """
  Only fields meaningful for this comparison are interpreted. Conditions
  are shared between the two runs. Socket choices may differ between sets.
  """
  alias Yap.Calculations.Combat.Pool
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
    hit_left: :hit_right,
    contacts: :other_contacts,
    clone: :other_clone,
    ally: :other_ally,
    reserved: :other_reserved,
    vortex: :other_vortex,
    placement: :other_placement,
    copies: :other_copies
  ]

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

  def fields(left, right, shared?) do
    attacks = [left, right]
    roles = Enum.map(attacks, & &1.mechanic)
    attacks? = Enum.any?(attacks, & &1.row)
    decay = :decay in roles
    vortex = :vortex in roles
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
         menu(:goal, "What matters most", @preferences, "sustain", :main),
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
      {attacks?,
       [
         n(:attack_ms, "Milliseconds per attack", 500, 100..5000, :play),
         n(:target_armour, "Enemy armour", 0, 0..1_000_000, :enemy),
         n(:target_elemental, "Enemy elemental resistance (%)", 0, -200..90, :enemy),
         n(:target_chaos, "Enemy chaos resistance (%)", 0, -200..90, :enemy)
       ]},
      {not shared? && left.row && right.row, [n(:other_ms, "Right · ms per attack (0 to match)", 0, 0..5000, :play)]},
      {left.repeat?, [n(:contacts, contacts, 1, 0..50, :play)]},
      {not shared? and right.repeat?, [n(:other_contacts, "Right · hits per multi-hit attack", 1, 0..50, :play)]},
      {decay,
       [
         n(:cycle, "Attacks before Dreamer’s Wrath", 3, 1..50, :play),
         n(:herald, "Herald of Chayula rank", right.ctx.rank, 1..20, :play)
       ]},
      {left.mechanic == :vortex, vortex_fields(if(shared?, do: :rotation, else: :left))},
      {not shared? and right.mechanic == :vortex, vortex_fields(:right)},
      {vortex, [n(:distance, "Metres from vortex to target", 2, 0..30, :play)]},
      {left.mirage, [n(:clone, clone, 0, 0..99_999_999, :allies)]},
      {not shared? and right.mirage, [n(:other_clone, "Right · Mirage damage/s", 0, 0..99_999_999, :allies)]},
      {left.allies != [], [n(:ally, left_ally, 0, 0..99_999_999, :allies)]},
      {not shared? and right.allies != [], [n(:other_ally, "Right · ally damage/s", 0, 0..99_999_999, :allies)]},
      {allies, [n(:uptime, "Seconds allies attack", 30, 0..30, :allies)]},
      {attacks?, [n(:start, "Seconds before acting", 0, 0..10, :play)]},
      {observable?(left), [n(:hit_left, left_hit, 0, 0..99_999_999, :play)]},
      {not shared? and observable?(right), [n(:hit_right, "Right · observed damage per hit", 0, 0..99_999_999, :play)]}
    ]

    for {show, fields} <- controls, show, field <- fields, do: Map.put(field, :help, help(field.key, chaos))
  end

  # The target distance is a shared condition. Rank and placement belong
  # to the bow, and connected copies are measured on that setup.
  defp vortex_fields(side) do
    fields = [
      n(:vortex, "Blazing Vortex rank on bow", 1, 1..20, :play),
      n(:placement, "Milliseconds to place a vortex", 600, 100..5000, :play),
      n(:copies, "Copies hitting per interception", 1, 0..20, :play)
    ]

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
  defp observable?(%{row: row}), do: row.main["id"] != "ViperStrikePlayer"

  defp help(key, _) when key in [:contacts, :other_contacts],
    do: "Use observed hits on one enemy. Exclude Shades and missed knives."

  defp help(key, _) when key in [:hit_left, :hit_right],
    do: "Optional average after mitigation on this enemy. Zero uses weapon ranges."

  defp help(key, _) when key in [:copies, :other_copies],
    do: "Per projectile caught. Limited by the rank and travel distance."

  defp help(:attack_ms, _), do: "Time between attacks after speed modifiers. 500 ms means two per second."
  defp help(:other_ms, _), do: "Enter 100–5000 ms, or zero to match the left attack."
  defp help(:resist, _), do: "Include penalties and bonuses outside tracked gear and passives."
  defp help(:chaos, true), do: "Before doubling. Chayula’s Gift moves part of a physical hit to chaos."
  defp help(:mana, _), do: "Used only when limiting spending. Include mana available for incoming hits."

  defp help(key, _) when key in [:reserved, :other_reserved],
    do: "Enter Life reserved by skills only. Passive reservations are included automatically."

  defp help(:regen, _), do: "Before Mind Over Matter."

  defp help(key, _) when key in [:clone, :other_clone],
    do: "Observed after mitigation with the separate socket installed. Zero leaves it unmeasured."

  defp help(key, _) when key in [:ally, :other_ally],
    do: "Observed after mitigation. Use zero to leave ally damage unmeasured."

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

  defp parse_field(%{options: opts}, choice) when is_list(opts) do
    if List.keymember?(opts, choice, 1), do: choice
  end

  defp parse_field(%{key: key}, "")
       when key in [:hit_left, :hit_right, :other_ms, :ally, :other_ally, :clone, :other_clone], do: 0

  defp parse_field(field, value) when is_binary(value) and byte_size(value) <= 9 do
    case Integer.parse(value) do
      {n, ""} when n >= field.min and n <= field.max ->
        if field.key != :other_ms or n == 0 or n >= 100, do: n

      _ ->
        nil
    end
  end

  defp parse_field(_, _), do: nil
end
