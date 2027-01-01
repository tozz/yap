defmodule Yap.Explore.Synergies do
  @moduledoc """
  Fit a reviewed sequence into a saved snapshot, leaving every original
  row in place. The result is a server-held proposal for a private copy.
  """

  alias Yap.{Calculations, Explore, Gems, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.Interactions
  alias Yap.Calculations.Synergies.{Checks, Evidence, Links, Recipes, Sequence}
  alias Yap.Explore.{Availability, Routing}
  alias Yap.Gems.Scaling

  @derive {Inspect, only: [:topic, :scenario, :id, :status]}
  defstruct [
    :source,
    :at,
    :set,
    :topic,
    :scenario,
    :revision,
    :id,
    :title,
    :buttons,
    :fallback,
    :cost,
    :encounter,
    :status,
    :rows,
    :gear_changed?,
    preview: [],
    issues: [],
    added: 0,
    sockets: 0
  ]

  def run(ws, at, set, topic, scenario) do
    Scaling.with_cache(fn ->
      with true <- List.keymember?(Recipes.scenarios(), scenario, 0),
           true <- set in Explore.sets(ws, at),
           {:ok, tree} <- Trees.fetch(ws.plan["revision"]),
           {:ok, initial} <- Calculations.prepare_saved(ws, at, set),
           revision =
             initial.gem_revision || get_in(initial.gear, [:review, :checked_grants]) || initial.scaling_revision,
           {:ok, %{"gems" => gems, "patch" => patch}} <- Gems.fetch(revision),
           true <- patch == Gems.patch(tree.version),
           snapshot = Explore.snapshot(ws, at),
           topic = if(is_nil(topic), do: Recipes.default(snapshot["skills"] || [], set, ws.plan["class"]), else: topic),
           [_ | _] = recipes <- Recipes.list(topic, scenario) do
        original = Routing.project(ws.plan, %{at: at, tree: snapshot}, :copy)
        plan = Routing.project(ws, %{at: at, tree: snapshot}, :copy)
        keys = Enum.flat_map(recipes, &Sequence.keys/1) |> Enum.uniq()
        verified = Evidence.verified(gems, revision, keys)
        ctx = %{ws: ws, tree: tree, gems: gems, verified: verified, plan: plan, effects: Links.effects(initial)}
        # Resolve an existing, verified source before fitting a new row.
        # The alternative leaves any socketed Grim Bargain in place.
        fortune = Map.has_key?(initial.passives, "63282")

        base = %__MODULE__{
          source: Routing.source(ws),
          at: at,
          set: set,
          revision: revision,
          topic: topic,
          scenario: scenario,
          gear_changed?: plan != original
        }

        choices =
          recipes
          |> Enum.map(fn recipe ->
            chosen = if fortune && recipe.id == :eclipse, do: Recipes.fortune(recipe), else: recipe
            proposal(ctx, base, chosen)
          end)
          |> Enum.sort_by(&rank/1)
          |> fallbacks()

        {:ok, choices}
      else
        _ -> {:error, :invalid}
      end
    end)
  end

  defp proposal(ctx, base, recipe) do
    recipe = %{recipe | steps: Links.adapt(recipe.steps, ctx.effects)}
    choice = %{base | id: recipe.id, title: recipe.title, buttons: recipe.buttons, fallback: recipe.fallback}
    set = choice.set

    with {:ok, links} <- Links.preview(ctx.tree, ctx.gems, ctx.verified, ctx.plan, set, recipe.steps),
         candidate = %{choice | rows: links.rows},
         plan = sockets(ctx.plan, candidate),
         {:ok, input} <- Calculations.prepare_saved(%{ctx.ws | plan: plan}, :current, set) do
      report = Calculations.evaluate(input)
      cost = Links.cost(links.rows, ctx.gems, input, report.totals)
      {ordered, checks} = Checks.evaluate(recipe, choice.scenario, input, report, cost)
      shared = shared_links(ctx.ws, choice, links.preview)
      restrictions = permission(ctx.ws, input, cost) ++ progression(links.rows, ctx.gems, set, ctx.ws.level)

      issues =
        availability(ctx.ws, set, report) ++ checks ++ restrictions ++ shared ++ Enum.map(links.skipped, &{:note, &1})

      preview = Enum.map(ordered, fn step -> Enum.find(links.preview, &(&1.id == step.skill)) end)

      %{
        candidate
        | preview: preview,
          cost: cost,
          encounter:
            Interactions.project(input, report, links.rows, ctx.gems,
              scenario: choice.scenario,
              squire: ctx.ws.squire_skill
            ),
          issues: issues,
          status: status(issues),
          added: Enum.count(preview, &is_nil(&1.before)),
          sockets: Enum.sum_by(preview, &Enum.count(&1.supports, fn support -> support.added? end))
      }
    else
      {:error, message} when is_binary(message) -> blocked(choice, message)
      _ -> blocked(choice, "The selected snapshot could not be verified.")
    end
  end

  # A single skill row can be enabled on more than one weapon set. The
  # selected sequence is local, but its added supports affect every set.
  defp shared_links(ws, choice, preview) do
    for set <- Explore.sets(ws, choice.at) -- [choice.set],
        row <- preview,
        row.before == "all" or (is_binary(row.before) and String.contains?(row.before, set)),
        additions = for(link <- row.supports, link.added?, do: link.name),
        additions != [] do
      name = %{"1" => "I", "2" => "II", "3" => "III"}[set]

      {:note,
       "Set #{name} also gains #{Enum.join(additions, ", ")} on #{row.name}. Check its conditions separately on that set."}
    end
  end

  defp progression(rows, gems, set, level) do
    case Yap.Calculations.Progression.check(Links.active(rows, set), gems, level) do
      :ok -> []
      {:error, {:skill_level, name, minimum}} -> [{:blocked, "#{name} requires character level #{minimum}."}]
    end
  end

  defp permission(ws, input, %{companions: [_, _, _ | _]}) do
    effigy =
      Enum.find_value(input.gear["uniques"], fn {key, item} ->
        with {:ok, _, flags, _} <- Yap.Calculations.Profiles.fetch(item, input.gear),
             true <- :distinct_companions in flags do
          "unique:" <> key
        else
          _ -> nil
        end
      end)

    cond do
      is_nil(effigy) ->
        [{:blocked, "Permission for three types is unverified on this patch."}]

      effigy in ws.availability.excluded ->
        [{:blocked, "Your item rules exclude Sylvan’s Effigy."}]

      ws.availability.mode == :ssf and effigy not in Availability.owned(ws.items) ->
        [{:blocked, "Sylvan’s Effigy is a missing drop in solo self-found."}]

      true ->
        []
    end
  end

  defp permission(_, _, _), do: []

  defp availability(ws, set, report) do
    case Availability.check(ws, ws.slots, set, report) do
      :ok -> []
      {:error, :excluded_item} -> [{:blocked, "Remove excluded equipment before using this setup."}]
      {:error, :required_item} -> [{:blocked, "Equip each required item and meet its requirements on this set."}]
      _ -> [{:blocked, "Review the item rules for this patch first."}]
    end
  end

  defp blocked(choice, message), do: %{choice | status: :blocked, issues: [{:blocked, message}]}

  defp status(issues) do
    cond do
      List.keymember?(issues, :blocked, 0) -> :blocked
      List.keymember?(issues, :conditional, 0) -> :conditional
      true -> :compatible
    end
  end

  defp rank(choice) do
    {choice.status == :blocked, choice.status == :conditional, choice.added, choice.buttons}
  end

  defp fallbacks(choices) do
    Enum.map(choices, fn choice ->
      simpler = Enum.find(choices, &(&1.id == choice.fallback and &1.status != :blocked))

      if choice.fallback && is_nil(simpler) do
        fallback = Enum.find(choices, &(&1.id != choice.id and &1.status != :blocked and &1.buttons <= choice.buttons))
        %{choice | fallback: fallback && fallback.id}
      else
        choice
      end
    end)
  end

  def changed?(choice), do: Enum.any?(choice.preview, & &1.changed?)

  # Give Improve a concrete alternative for this set. A changed weapon
  # assignment alone is not a new support or a new way to play.
  def suggestion(ws, at, set, scenario) do
    rows = Explore.snapshot(ws, at)["skills"] || []
    active = for row <- Links.active(rows, set), do: row["id"]

    best =
      Enum.find_value(Recipes.matching(active), fn topic ->
        with {:ok, choices} <- run(ws, at, set, topic, scenario) do
          Enum.find_value(choices, &addition(&1, active))
        else
          _ -> nil
        end
      end)

    {:ok, best}
  end

  defp addition(%{status: :blocked}, _), do: nil

  defp addition(choice, active) do
    if Enum.any?(choice.preview, &(&1.id in active)) do
      additions =
        Enum.flat_map(choice.preview, fn
          %{before: nil} = row -> [row.name]
          row -> for link <- row.supports, link.added?, do: "#{link.name} on #{row.name}"
        end)

      if additions != [] do
        %{
          topic: choice.topic,
          selected: choice.id,
          scenario: choice.scenario,
          title: choice.title,
          additions: additions
        }
      end
    end
  end

  def confirm(ws, %__MODULE__{} = proposal, plan) do
    with true <- proposal.source == Routing.source(ws) or {:error, :stale},
         true <- proposal.status in [:compatible, :conditional] and changed?(proposal),
         :ok <- Availability.ready(ws.availability),
         {:ok, choices} <- run(ws, proposal.at, proposal.set, proposal.topic, proposal.scenario),
         true <- proposal in choices or {:error, :stale},
         tree = Explore.snapshot(ws, proposal.at),
         current = Routing.project(%{ws | plan: plan}, %{at: proposal.at, tree: tree}, :copy),
         copy = sockets(current, proposal),
         {:ok, tree} <- Trees.fetch(copy["revision"]),
         {:ok, _} <- Plan.validate(tree, copy) do
      {:ok, copy}
    else
      false -> {:error, :invalid}
      error -> error
    end
  end

  defp sockets(plan, proposal) do
    Map.merge(plan, %{"skills" => proposal.rows, "gem_revision" => proposal.revision})
  end
end
