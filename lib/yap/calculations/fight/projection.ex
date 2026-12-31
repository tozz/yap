defmodule Yap.Calculations.Fight.Projection do
  @moduledoc """
  A temporary, explicitly labelled equipment assumption for generated
  attacks. Only a catalogue target can supply a plain weapon or the
  lower endpoint of a speed roll. Never infer a roll on an owned item.
  """
  alias Yap.Calculations
  alias Yap.Calculations.Combat.Speed
  alias Yap.Calculations.Mechanics.Release
  alias Yap.Calculations.Requirements

  def prepare(input, report, %{targets: slots, skills: ["SkillGemViperStrike" | _]}) do
    set = input.weapon_set
    slot = "main" <> set
    items = input.equipment.items

    if slot not in slots and match?(%{type: "Dagger", damage: damage} when map_size(damage) > 0, items[slot]) do
      # An owned dagger can still be paired with target gloves.
      case speed(input, slots) do
        {_, 0} -> {input, report, nil}
        {projected, speed} -> {projected, Calculations.evaluate(projected), %{speed: speed}}
      end
    else
      target_weapon(input, report, set, slot, slots)
    end
  end

  def prepare(input, report, _), do: {input, report, nil}

  defp target_weapon(input, report, set, slot, slots) do
    items = input.equipment.items

    with true <- slot in slots,
         %{id: "base:" <> key, type: "Dagger", damage: damage} when map_size(damage) == 0 <- items[slot],
         false <- Requirements.dual_wielding?(items, set),
         true <- Release.weapon?(input.gear, key),
         %{"properties" => properties, "implicits" => implicits} <- input.gear["bases"][key],
         true <- is_list(implicits) and Enum.all?(implicits, &neutral?(input.gear, &1)),
         %{"physical_damage_min" => lo, "physical_damage_max" => hi, "attack_time" => ms}
         when is_integer(lo) and lo > 0 and is_integer(hi) and hi >= lo and ms in 100..5000 <- properties do
      ranges = %{"physical" => %{"min" => lo, "max" => hi}}
      input = put_in(input.equipment.items[slot].damage, ranges)
      {input, speed} = speed(input, slots)
      {input, Calculations.evaluate(input), %{hand: items[slot].name, low: lo, high: hi, interval: ms, speed: speed}}
    else
      _ -> {input, report, nil}
    end
  end

  defp neutral?(gear, id) do
    match?([%{"id" => "local_break_X_armour_with_ambushing_skills"}], gear["mods"][id]["stats"])
  end

  defp speed(input, slots) do
    for slot <- slots,
        item = input.equipment.items[slot],
        {:attack_speed, _, %Range{first: low, last: high}} <- item.bonuses,
        low > 0 and low <= high,
        is_nil(item.values[:attack_speed]),
        reduce: {input, 0} do
      {input, amount} ->
        {put_in(input.equipment.items[slot].values[:attack_speed], low), amount + low}
    end
  end

  # The default half-second interval on an owned weapon is editable.
  # Apply the same skill speed and supports even without a projected base.
  def interval(%{skills: %{"ViperStrikePlayer" => row}} = ctx, "SkillGemViperStrike") do
    ms = get_in(ctx, [:projection, :interval]) || 500
    speed = Speed.bonus(ctx, row)
    factor = 100 + Map.get(row.main["static"], "attack_speed_multiplier", 0)
    round(ms * 10_000 / (max(1, factor) * max(1, 100 + speed))) |> max(100) |> min(5000)
  end

  def interval(ctx, skill) do
    row = Enum.find_value(ctx.skills, fn {_, row} -> if row.key == skill, do: row end)
    Speed.default_interval(ctx, row)
  end

  def note(%{projection: %{hand: _} = target}) do
    speed = if target.speed > 0, do: " Minimum increased attack speed from target items · #{target.speed}%.", else: ""

    "Projected with an unmodified #{target.hand} (#{target.low}–#{target.high} Physical, #{target.interval} ms base interval).#{speed} Ambush armour breaks are excluded. "
  end

  def note(%{projection: %{speed: speed}}),
    do: "Uses displayed weapon damage and minimum increased attack speed from target items · #{speed}%. "

  def note(_), do: ""
end
