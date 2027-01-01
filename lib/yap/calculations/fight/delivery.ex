defmodule Yap.Calculations.Fight.Delivery do
  @moduledoc """
  Identify the part of a replay that two builds can compare. Player
  damage, an ally's own hit and damage granted by a link or a weapon are
  different observations. Keep the same observed sources on both sides.
  An omitted base attack is never a measured zero.
  """
  alias Yap.Calculations.Combat.Roster

  def conditions(values) do
    fields = for {key, _} <- Roster.sides(), do: key

    Map.take(
      values,
      fields ++ ~w(target_armour target_elemental target_chaos mana recovery dash_burst empowered burst_hand)a
    )
  end

  # The player can pay for an attack while the link runs out before
  # the Squire's first hit. Only the two normal runs expect a link.
  def blocked?(%{metric: :linked, uncertain: false, other: %{uncertain: false}} = fight) do
    Enum.all?([fight.normal, fight.other.normal], fn run ->
      is_binary(run[:stopped]) and not linked_hit?(run)
    end)
  end

  def blocked?(%{metric: :attack, uncertain: false, other: %{uncertain: false}} = fight) do
    Enum.all?(runs(fight), &(&1.count == 0 and (&1[:attacks] || 0) == 0 and is_binary(&1[:stopped])))
  end

  def blocked?(_), do: false

  defp linked_hit?(run) do
    actors = get_in(run, [:breakdown, :formation, :actors]) || []
    Enum.any?(actors, &(&1.id == :squire and &1.linked > 0))
  end

  def comparable?(%{unpriced_attack: name}) when is_binary(name), do: false
  def comparable?(%{other: %{unpriced_attack: name}}) when is_binary(name), do: false
  def comparable?(%{metric: :rotation}), do: false
  def comparable?(%{metric: :follow_up, mechanic: :cloud_blast}), do: false
  def comparable?(%{metric: metric}) when metric in [:projectiles, :glory], do: false
  def comparable?(%{metric: :linked} = fight), do: not blocked?(fight)

  def comparable?(%{metric: :attack} = fight) do
    not blocked?(fight) and Enum.all?(runs(fight), &is_number(&1[:damage]))
  end

  def comparable?(%{metric: :companions} = fight) do
    Enum.all?(runs(fight), fn run ->
      group = get_in(run, [:breakdown, :formation])
      is_map(group) and group.actors != [] and Enum.all?(group.actors, &is_map(&1.source))
    end)
  end

  def comparable?(_), do: true

  def runs(fight), do: [fight.normal, fight.conservative, fight.other.normal, fight.other.conservative]

  def basis(fight) do
    # A setup takes time and resources. Removing it must never count
    # as a gain while its curse or buff remains outside the subtotal.
    key = {fight.key, fight.other.key, fight[:setup], fight.other[:setup], model(fight)}
    {key, fight[:conditions], Enum.map(runs(fight), &coverage/1)}
  end

  defp model(%{mechanic: type} = fight) when type in [:thunder, :slam] do
    {fight.normal[:basis], Map.take(fight.assumptions, [:mana, :recovery, :weapon_ms, :shock_ms])}
  end

  defp model(%{metric: :linked} = fight), do: fight[:linked_attack]
  defp model(fight), do: fight.normal[:basis]

  defp coverage(run, restoring \\ nil)

  defp coverage(%{breakdown: %{formation: %{actors: members} = group}}, restoring) do
    keys =
      for actor <- members do
        source = if actor.weapon in [:minimum, :plain], do: :target, else: actor.weapon

        measured = is_map(actor.source) and not (restoring == :linked and actor.id == :squire)

        {actor.id, actor.raw, actor.stopped, source, measured, Enum.sort(actor.excluded), actor.cold_conversion}
      end

    {Enum.sort(keys), group[:mark_issue], group.budget[:beast_basis]}
  end

  defp coverage(_, _), do: nil

  # Compare actions when there was no player hit to price. A newly
  # paid link can introduce the Squire's first measured source. Preserve
  # any independent damage the party could already deliver.
  def restored?(before, next) do
    blocked?(before) and before.key == next.key and before.other.key == next.other.key and
      next.setup in [nil, before.setup] and next.other.setup in [nil, before.other.setup] and
      before[:linked_attack] == next[:linked_attack] and before.conditions == next.conditions and paid?(next) and
      Enum.all?(Enum.zip(runs(before), runs(next)), fn {a, b} ->
        b.minimum_life >= a.minimum_life and coverage(a, before.metric) == coverage(b, before.metric) and
          keeps_party?(a, b)
      end)
  end

  # A later stop is still reported. A paid attack improves on failing
  # at the opener even when Mana does not recover.
  defp paid?(%{metric: :attack, normal: %{unit: :charged}} = fight) do
    # The stress case disables Shock, so it can only deliver uncharged slams.
    Enum.all?([fight, fight.other], &(&1.normal.count > 0 and &1.conservative.slams > 0))
  end

  defp paid?(%{metric: :attack} = fight), do: Enum.all?(runs(fight), &(&1.count > 0))

  defp paid?(%{metric: :linked} = fight) do
    Enum.all?([fight, fight.other], fn side ->
      # In the harder run the Squire stays out of link range.
      linked_hit?(side.normal) and
        (is_nil(side[:linked_attack]) or (side.normal.attacks > 0 and side.conservative.attacks > 0))
    end)
  end

  defp keeps_party?(a, b) do
    prior = get_in(a, [:breakdown, :formation, :actors]) || []
    active = get_in(b, [:breakdown, :formation, :actors]) || []

    Enum.all?(prior, fn actor ->
      Enum.any?(active, fn other ->
        actor.id == other.id and actor.raw == other.raw and
          (is_nil(actor.source) or (is_map(other.source) and other.source.total >= actor.source.total))
      end)
    end)
  end

  def subtotal(%{breakdown: %{total: %{} = value}}), do: value
  def subtotal(_), do: nil

  def measure(%{metric: metric, normal: run} = fight) when metric in [:attack, :linked, :companions] do
    with %{} = total <- subtotal(run), %{} = second <- subtotal(fight.other.normal) do
      group = run.breakdown.formation

      %{
        damage: total.sustain,
        other: second.sustain,
        opening: total.opening,
        basis: run[:basis] || metric,
        allies: group != nil and group.total != nil,
        partial: !!(group && !group.complete),
        unit: run[:unit] || metric
      }
    end
  end

  def measure(_), do: nil
end
