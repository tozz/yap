defmodule Yap.Explore.CharacterPlan.Enablers do
  @moduledoc """
  Turn a verified provider into a separate search hypothesis. An unlock
  can change the set of useful branches, the value of every small passive
  or the cost of the action. Fit from scratch and check the result again.
  The player's constraints always apply to both sides of the comparison.
  """
  alias Yap.Calculations.Mechanics.{Index, SmallPassives}
  alias Yap.Calculations.Rules
  alias Yap.Explore.CharacterPlan.{Draft, Style}

  def expand(%{draft: %{ascendancy: branch, skills: [], ascendancy_points: points} = d} = ctx, candidates)
      when branch in ["Witch3", "Witch3b"] and points >= 4 and d.mechanic == nil and d.synergy == nil and d.grant == nil do
    index = Map.get_lazy(ctx, :index, fn -> Index.load(ctx) end)

    case Index.recommendations(index, :persistent_curse) do
      [%{source: {:ascendancy, key}}] -> curse_options(ctx, index, key, candidates)
      _ -> candidates
    end
  end

  def expand(%{draft: %{ascendancy: branch, ascendancy_points: points}} = ctx, candidates)
      when branch in ["Warrior1", "Witch2", "Huntress3", "Duelist2"] and points > 0 do
    goal = Draft.objective(ctx.draft)
    fixed_life = Map.get(Draft.effects(ctx, goal), :fixed_life, 0) > 0
    index = Map.get_lazy(ctx, :index, fn -> Index.load(ctx) end)

    sources =
      cond do
        branch == "Warrior1" and points >= 4 and Index.sources(index, :expanded_inventory) != [] ->
          Index.recommendations(index, :small_passive_bonus)

        branch == "Witch2" and not fixed_life ->
          Index.recommendations(index, :sanguimancy)

        branch == "Huntress3" and points >= 4 and ctx.draft.ritual_unlocked and not fixed_life ->
          Index.recommendations(index, :sprint_self_hit)

        branch == "Duelist2" and points >= 2 ->
          Index.recommendations(index, :ally_attack)

        true ->
          []
      end

    for dir <- candidates,
        variant <- variants(dir, sources, goal),
        uniq: true,
        do: variant
  end

  def expand(_, candidates), do: candidates

  # Schedule the lasting curse as a requirement. Let the same selection
  # that sees the fitted weapon, conversions and level choose the curse.
  defp curse_options(ctx, index, key, candidates) do
    pool = Style.index(ctx)

    curses =
      for %{source: {:skill, id}} <- Index.recommendations(index, :self_cast_curse),
          %{minimum: level, utility: :curse} <- [pool[id]],
          level <= ctx.draft.level,
          do: id

    Enum.flat_map(candidates, fn dir ->
      if curses != [] and dir.skills != [] and Enum.all?(dir.skills, &eligible_for_curse?(pool[&1])) do
        variant = Map.merge(dir, %{enabler: key, curses: curses, title: dir.title <> " · Lasting curse"})
        [variant, dir]
      else
        [dir]
      end
    end)
  end

  defp eligible_for_curse?(%{tags: tags}), do: "AppliesCurse" not in tags
  defp eligible_for_curse?(_), do: false

  defp variants(%{skills: skills} = dir, [%{source: {:ascendancy, key}}], goal)
       when skills != [] or key == "8415" do
    existing = get_in(dir, [:discovery, :pins]) || []

    cond do
      key in existing or is_map_key(goal.pins, key) ->
        [dir]

      key == SmallPassives.key() ->
        boosted = Map.put(%{dir | title: dir.title <> " · Hulking Form"}, :enabler, key)
        if dir[:discovery], do: [dir, boosted], else: [boosted, dir]

      key == "8415" ->
        [Map.put(dir, :enabler, key)]

      key in ["38813", "52006"] and is_nil(dir[:grant]) and is_nil(dir[:discovery]) ->
        title = if key == "38813", do: "Queen’s Procession", else: "Summon Squire"
        [Map.put(%{dir | title: dir.title <> " · " <> title}, :enabler, key), dir]

      true ->
        [dir]
    end
  end

  defp variants(dir, _, _), do: [dir]

  def alternatives(%{enabler: "8415"} = dir), do: [dir, Map.delete(dir, :enabler)]
  def alternatives(dir), do: [dir]

  def pin(goal, %{enabler: key}), do: %{goal | pins: Map.put_new(goal.pins, key, true)}
  def pin(goal, _), do: goal

  def verify(%{direction: %{enabler: "30115"}} = setup, input, _, report) do
    gains =
      for {_, %{small: true} = entry} <- input.passives,
          scaled = Rules.contributions(entry, input),
          ordinary = Rules.contributions(Map.delete(entry, :small), input),
          Enum.any?(setup.goal.weights, fn {stat, w} ->
            w > 0 and not is_map_key(report.blockers, stat) and Map.get(scaled, stat, 0) > Map.get(ordinary, stat, 0)
          end),
          do: entry

    if SmallPassives.active?(input) and gains != [] do
      {:ok,
       [
         "Hulking Form improves a weighted bonus on #{length(gains)} small passives. Its branch costs four Ascendancy points."
       ]}
    else
      {:error, :source}
    end
  end

  def verify(%{direction: %{enabler: "8415"}, budget: budget}, _, branches, _) do
    # A single point can reach only a minor beyond the free entrance.
    # Require a verified notable as soon as the allowance can reach one.
    benefit = Enum.any?(branches, &(&1.verified and &1.key != "8415"))

    if benefit or (budget.ascendancy_limit == 1 and budget.ascendancy == 1) do
      {:ok, []}
    else
      {:error, :source}
    end
  end

  def verify(%{direction: %{enabler: key}}, _, branches, _) do
    if Enum.any?(branches, &(&1.verified and &1.key == key)), do: {:ok, []}, else: {:error, :source}
  end

  def verify(_, _, _, _), do: {:ok, []}
end
