defmodule Yap.Calculations.Combat.Findings do
  @moduledoc false

  alias Yap.Calculations.Interactions.Context

  def summary(a, b, values, choices \\ [])

  def summary(a, b, %{goal: "combined"}, _) do
    alias Yap.Calculations.Combat.Allies

    case {Allies.combined(a), Allies.combined(b)} do
      {%{} = first, %{} = second} ->
        compare(a, b, first.sustain, second.sustain, "more combined damage/s", "Same combined damage over 30 s.")

      _ when a.missing_attack or b.missing_attack ->
        "The selected attack is unavailable. Ally damage is shown separately."

      {nil, %{} = result} when a.title == "Player only" ->
        "Player and ally attacks · #{Context.number(result.sustain)} damage/s over 30 s."

      _ ->
        "Check each ally’s base hit, supports and Spirit. Leave observed party damage at zero."
    end
  end

  def summary(a, b, %{goal: "survival"}, _) do
    case a.defence.provisional || b.defence.provisional do
      nil -> survival(a, b)
      reason -> "Provisional comparison. #{reason}"
    end
  end

  def summary(%{skill: nil}, %{skill: nil}, _, [%{options: [_, _ | _]}]) do
    "Choose another player attack to compare damage. You can still check survival below."
  end

  def summary(%{mode: :plain}, %{mechanic: :thunder, output: %{charged: 0}}, _, _) do
    "No charged slams landed. Check the final strike’s Shock, time to Siphoning Strike and available Mana."
  end

  def summary(a, b, %{goal: "simple"}, _) do
    cond do
      not a.accountable or not b.accountable ->
        "Check the missing inputs before choosing by action count."

      min(a.output.total, b.output.total) < max(a.output.total, b.output.total) * 0.95 ->
        better = if a.output.total > b.output.total, do: a, else: b
        "#{better.title} keeps more damage. The other timing gives up over 5%."

      true ->
        compare(
          a,
          b,
          -a.output.actions,
          -b.output.actions,
          "fewer actions over 30 s",
          "Same number of actions over 30 s."
        )
    end
  end

  def summary(a, b, v, _), do: damage(a, b, v)

  defp survival(a, b) do
    case {a.defence.max_hit, b.defence.max_hit} do
      {:immune, :immune} -> "Both setups ignore this hit type."
      {:immune, _} -> "#{a.title} is immune to this hit type."
      {_, :immune} -> "#{b.title} is immune to this hit type."
      {x, y} -> compare(a, b, x, y, "more raw damage before a lethal hit", "Same maximum hit at full resources.")
    end
  end

  defp damage(a, b, v) do
    cond do
      is_nil(a.skill) and is_nil(b.skill) and get_in(b, [:output, :breakdown, :formation, :budget, :blocked]) == true ->
        b.output.breakdown.formation.budget.issue

      is_nil(a.skill) and is_nil(b.skill) and is_map(get_in(b, [:output, :breakdown, :total])) ->
        "Ally attacks only. Compare the included sources and their time in range below."

      a.output.allies != b.output.allies and a.output.total == b.output.total ->
        "Compare ally output separately from the player’s damage."

      is_nil(a.skill) and is_nil(b.skill) ->
        "No player attack to compare. You can still test survival."

      not a.accountable or not b.accountable ->
        "Partial comparison. Check the missing inputs before choosing by damage."

      v.goal == "opening" ->
        compare(
          a,
          b,
          a.output.opening,
          b.output.opening,
          "more player damage in 3 s",
          "Same player damage in the first 3 s."
        )

      true ->
        compare(
          a,
          b,
          a.output.sustain,
          b.output.sustain,
          "more player damage/s",
          "Same estimated player damage over 30 s."
        )
    end
  end

  defp compare(a, b, x, y, unit, tie) do
    difference = abs(x - y)

    if difference < 0.005 do
      tie
    else
      title = if x > y, do: a.title, else: b.title
      "#{title} · #{Context.number(difference)} #{unit}."
    end
  end

  def notes(a, b, v, shared) do
    sides = [a, b]
    defences = Enum.map(sides, & &1.defence)
    poisoned = Enum.any?(sides, & &1.output.poison)
    mirage = Enum.any?(sides, &Enum.any?(&1.output.allies, fn actor -> actor.triggers end))
    pressure = Enum.any?(sides, &(&1.skill && (&1.defence.warning || &1.defence.lethal)))

    ([
       if(shared, do: threshold(a, b)),
       if(pressure,
         do:
           "Damage assumes uninterrupted play. Check when a lethal hit or missed payment interrupts it under pressure."
       ),
       if(v.scenario == "packs",
         do:
           "Each 3 s group starts on a fresh enemy. Remaining poison and Decay are lost. No extra damage from nearby kills."
       ),
       if(v[:cycle] || v[:other_cycle],
         do:
           "Wrath takes 0.6 s with no listed cost. No kill, spread, passive Decay loss or extra impale damage is assumed."
       ),
       if(v[:cycle] || v[:other_cycle],
         do:
           "The Herald indicator marks a threshold. A Decay cap is unconfirmed. Set a trial cap to test how early to detonate."
       ),
       if(v[:extract] || v[:other_extract],
         do:
           "Only the first throw feeds each channel. Count one hit per extraction and up to one per completed orbit on that target. Enter average damage after mitigation and costs per extraction. Other blades and Impale releases are excluded."
       ),
       if(v[:blade_source] == "weapon" or v[:other_blade_source] == "weapon",
         do:
           "Ordinary Blade Vortex hits use the gem’s attack multiplier with the dagger ranges. No enhanced blades, additional Impales or weapon blades."
       ),
       if(v[:vortex] || v[:other_vortex],
         do:
           "One vortex at a time. Intercepted shots replace direct hits. Excludes ground damage, placement hits, secondary shards, chains and ignite."
       ),
       if(mirage,
         do:
           "Mirage uptime assumes a separate compatible socket. Enter its damage after the clone penalty. No automatic hits or extra copies."
       ),
       if(poisoned,
         do:
           "Stab hits land main hand first. Virulent Burst follows only confirmed dashes or empowered attacks. All share the ordinary poison limit. Necrotic damage is excluded."
       ),
       if(Enum.any?(defences, & &1.ghost_active),
         do: "Ghost Dance can regenerate Energy Shield for 4 s after a shroud is consumed."
       ),
       if(Enum.any?(defences, & &1.mana_defence) and v.resources == "open",
         do: "Choose Limit spending to include Mana absorption, recovery and action costs."
       ),
       if(Enum.any?(defences, fn d -> Enum.any?(d.status, fn {_, s} -> s != :known end) end),
         do: "Some defence rolls or requirements are unconfirmed. Verify the ratings in Equipment."
       ),
       if(v.goal in ["sustain", "simple", "opening"] && (v[:ally] || v[:other_ally] || v[:clone] || v[:other_clone]),
         do:
           "Only player damage ranks rotations. Check reservations, ally equipment and time in range before comparing the subtotals."
       )
     ] ++ Enum.flat_map(defences, &[&1.recovery_limit, &1.provisional]))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  def threshold(_, %{copies: %{reachable: false}}), do: nil

  def threshold(a, %{copies: %{multiplier: factor, cap: cap}} = b) when b.output.interceptions > 0 and factor > 0 do
    missed = a.output.attacks - (b.output.attacks - b.output.interceptions)
    required = missed / (b.output.interceptions * factor)

    cond do
      required <= 0 ->
        nil

      cap == 1 and required > cap ->
        "Only one copy per interception can hit this enemy. That cannot cover the direct hits lost to setup."

      required > cap ->
        "Even #{cap} copies per interception cannot cover the direct hits lost to setup in this example."

      true ->
        "Breaking even on hits alone takes an average of #{Context.number(required)} connected copies per interception."
    end
  end

  def threshold(%{mode: :refresh} = a, b) do
    saved = b.output.attacks - a.output.attacks
    if saved > 0, do: "Refreshing saves #{saved} stabs. Compare the direct damage lost with the Mana and time saved."
  end

  def threshold(a, b) do
    missed = a.output.contacts - b.output.contacts
    gained = b.output.detonated + (b.output.blade_damage || 0)

    if missed > 0 and b.output.detonated > 0 and is_nil(b.output.poison) and
         (b.output.blade_contacts == 0 or is_number(b.output.blade_damage)) do
      "Over 30 s, the rotation trades #{missed} direct hits for #{Context.number(gained)} extra damage. The break-even point is #{Context.number(gained / missed)} damage per connected hit."
    end
  end
end
