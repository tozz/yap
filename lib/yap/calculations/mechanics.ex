defmodule Yap.Calculations.Mechanics do
  @moduledoc """
  Answer one question about one evaluated set. Permissions are independent
  of resource budgets. A conditional source is never proof of uptime, and
  two permissions for the same limit never add together.
  """

  alias Yap.Calculations.Report

  @outcomes [
    {:two, "Two different companions", [:kinship, :fostering, :effigy]},
    {:three, "Three different companions", [:effigy]},
    {:stack, "Stack ordinary poisons",
     [:building, :stacking, :toxicity, :bombardment, :snakebite, :viper, :escalating]},
    {:all_hits, "Use all hit damage for poison", [:plaguefinger]},
    {:necrotic, "Convert to Necrotic Poison", [:lethal, :splinter, :bite, :volley]}
  ]

  def outcomes, do: @outcomes
  def label(outcome), do: elem(List.keyfind(@outcomes, outcome, 0), 1)
  def roles(outcome), do: elem(List.keyfind(@outcomes, outcome, 0), 2)
  def parse(key), do: Enum.find_value(@outcomes, fn {id, _, _} -> if key == to_string(id), do: id end)

  def sources(catalogue, outcome) do
    for role <- roles(outcome),
        source = catalogue.passives[role] || catalogue.items[role] || catalogue.skills[role],
        do: source
  end

  def evaluate(outcome, catalogue, input, report) do
    providers = sources(catalogue, outcome)
    links = supported_hits(catalogue, input, report)

    states =
      Map.new(providers, fn
        %{kind: :support, role: role} -> {role, support_state(links)}
        source -> {source.role, presence(source, input, report)}
      end)

    active = for source <- providers, states[source.role] == :active, do: source.role
    blockers = blockers(outcome, report)
    uncertain = :provisional in Map.values(states)
    uncertain_block = outcome not in [:two, :three] and report.poison.status == :provisional

    status =
      cond do
        blockers != [] -> :blocked
        uncertain_block -> :provisional
        active != [] and outcome == :necrotic -> :conditional
        active != [] -> :allowed
        uncertain -> :provisional
        true -> :missing
      end

    %{
      outcome: outcome,
      status: status,
      active: active,
      states: states,
      names: for(source <- providers, source.role in active, do: source.name),
      blockers: blockers,
      notes: notes(outcome, catalogue, input, report, links),
      resources: resources(catalogue, input, report),
      incomplete: Report.incomplete?(report) or catalogue.pending != [] or catalogue.gems == %{}
    }
  end

  def permits?(result), do: result.status in [:allowed, :conditional]

  def companion_limit(report, certainty \\ :verified) do
    count =
      case certainty do
        :verified -> &known(report, &1)
        :possible -> &Map.get(report.totals, &1, 0)
      end

    cond do
      count.(:distinct_companions) > 0 -> :distinct
      count.(:two_companions) > 0 -> :two
      true -> nil
    end
  end

  def companions_allowed?(report, companions) do
    case companion_limit(report) do
      :distinct -> true
      :two -> length(companions) <= 2
      _ -> length(companions) <= 1
    end
  end

  defp presence(%{kind: :item, key: id, stat: stat}, _, report) do
    case Enum.find(report.effects, &(&1.stat == stat and &1.source.type == :item and &1.source.id == id)) do
      nil ->
        :absent

      effect ->
        if report.coverage.items[effect.source.key].unknown_requirements, do: :provisional, else: :active
    end
  end

  defp presence(%{kind: :skill, key: id, role: role}, _, report) do
    case Enum.find(report.skills, &(&1.id == id)) do
      nil -> :absent
      %{no_chaos: true} -> :no_chaos
      %{weapon: :unknown} -> :provisional
      %{weapon: :missing} -> :weapon
      _ when role == :viper and report.poison.uncertain_dual -> :provisional
      _ when role == :viper and not report.poison.dual_daggers -> :dual
      _ -> :active
    end
  end

  defp presence(%{key: key}, input, _) do
    if Map.has_key?(input.passives, key), do: :active, else: :absent
  end

  # A legal link may apply only to a minion, a triggered part, or a hit
  # which always inflicts Necrotic Poison. Only the reviewed player hit
  # establishes stacking. Other compatible hits remain unverified.
  defp supported_hits(catalogue, input, report) do
    support = catalogue.skills[:escalating]

    for {row, skill} <- Enum.zip(input.skills, report.skills),
        support && support.key in row.supports do
      gem = catalogue.gems[skill.id]

      state =
        cond do
          skill.no_chaos -> :no_chaos
          skill.weapon == :missing -> :weapon
          skill.weapon == :unknown -> :provisional
          not Enum.any?(gem["parts"] || [], &("Hit" in &1["types"])) -> :minion
          catalogue.skills[:bearer] && skill.id == catalogue.skills.bearer.key -> :necrotic_only
          catalogue.skills[:viper] && skill.id == catalogue.skills.viper.key -> :active
          true -> :provisional
        end

      {state, skill.name}
    end
  end

  defp support_state(links) do
    Enum.find(
      [:active, :provisional, :no_chaos, :minion, :necrotic_only, :weapon],
      :absent,
      &List.keymember?(links, &1, 0)
    )
  end

  defp blockers(outcome, _) when outcome in [:two, :three], do: []

  defp blockers(outcome, report) do
    poison = report.blockers[:poison] || []

    if outcome == :stack and report.poison.repeat_blocked do
      ["Lethal Venom prevents another ordinary poison until the first expires." | poison]
    else
      poison
    end
  end

  defp notes(outcome, catalogue, input, report, _) when outcome in [:two, :three] do
    two = known(report, :two_companions)
    distinct = known(report, :distinct_companions)
    passives = catalogue.passives

    [
      {outcome == :two and two > 1 and distinct == 0, "The two permissions overlap. They still allow only two types."},
      {distinct > 0 and two > 0, "Sylvan’s Effigy already covers the two-type limit."},
      {allocated?(input, passives[:kinship]),
       "Trusted Kinship gives 30% more reservation efficiency to companion skills and 20% less to other skills."},
      {allocated?(input, passives[:easy]), "Easy Going adds 25% increased companion reservation efficiency."},
      {allocated?(input, passives[:tame]),
       "The Natural Order lets Tame Beast capture unique beasts. Only one unique tamed beast can be summoned."},
      {known(report, :no_spirit) > 0, "You have no Spirit. Check other reservation resources before summoning."},
      {report.totals[:no_item_spirit] == 1, "Spirit on equipment is disabled."},
      {report.totals[:lord_of_wilds] == 1, "Lord of the Wilds halves Spirit."}
    ]
    |> enabled()
  end

  defp notes(outcome, catalogue, input, report, links) do
    passives = catalogue.passives
    totals = report.totals
    linked = for {:active, name} <- links, do: name
    restricted = for skill <- report.skills, skill.no_chaos, do: skill.name
    available = report.poison.status == :available
    stacking = available and outcome == :stack and not report.poison.repeat_blocked
    spear = known(report, :necrotic_weapon) > 0

    [
      {outcome == :stack and allocated?(input, passives[:stacking]),
       "Stacking Toxins still reduces poison magnitude by 20%."},
      {outcome == :stack and allocated?(input, passives[:building]),
       "Building Toxins still reduces poison duration by 20%."},
      {stacking and allocated?(input, passives[:toxicity]), Report.toxicity_effect()},
      {available and outcome == :stack and linked != [],
       "Escalating Poison applies only to supported hits from #{Enum.join(linked, ", ")}. Those poisons have 20% less duration."},
      {restricted != [], "Pure Brutality prevents chaos damage from #{Enum.join(restricted, ", ")}."},
      {stacking and report.poison.dual_daggers and
         Enum.any?(report.skills, &(&1.parts != [] and not &1.no_chaos)),
       "Dual daggers give Viper Strike’s initial hit extra capacity. The triggered burst is separate."},
      {available and outcome == :necrotic and allocated?(input, passives[:lethal]),
       "Lethal Venom gives ordinary poison a 50% chance to return as Necrotic Poison on expiry. Longer duration delays that roll."},
      {report.poison.status == :provisional, "An unverified item may grant Avatar of Fire and prevent poison damage."},
      {outcome == :all_hits and known(report, :no_elemental_ailments) > 0, "You cannot inflict elemental ailments."},
      {spear and available,
       "Splinter of Lorrata always poisons with the spear. Those poisons are Necrotic. You deal no elemental damage."},
      {spear and not available, "With Splinter of Lorrata you deal no elemental damage."},
      {outcome in [:stack, :all_hits] and totals[:hand_wraps] == 1, "Way of the Stonefist replaces glove modifiers."},
      {available and not is_nil(totals[:opening]),
       "The extra magnitude against unpoisoned enemies only applies on a fresh target."}
    ]
    |> enabled()
  end

  defp enabled(entries), do: for({true, message} <- entries, do: message)

  defp known(report, stat) do
    Enum.count(report.effects, fn effect ->
      effect.stat == stat and
        (effect.source.type == :passive or not report.coverage.items[effect.source.key].unknown_requirements)
    end)
  end

  defp allocated?(_, nil), do: false
  defp allocated?(input, source), do: Map.has_key?(input.passives, source.key)

  # Catalogue reservations are base amounts. A companion skill can summon
  # several minions, require a capture, or have no exported Spirit amount.
  # Never infer the number of types summoned from the number of gem rows.
  defp resources(catalogue, input, report) do
    sockets =
      for row <- input.skills,
          id <- [row.id | row.supports],
          gem = catalogue.gems[id],
          companion <- ["Companion" in (gem["tags"] || [])],
          companion or is_integer(gem["spirit"]) do
        %{name: gem["name"], spirit: gem["spirit"], companion: companion}
      end

    %{spirit: report.metrics[:spirit], sockets: sockets}
  end
end
