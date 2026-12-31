defmodule YapWeb.ExploreLive.Improve do
  use YapWeb, :live_component
  alias Yap.Explore
  alias Yap.Calculations.{Character, Mechanics, Objective, Respec, Safeguards, Target}
  alias Yap.Calculations.Synergies.Recipes
  alias Yap.Explore.{Improvement, Routing}
  alias YapWeb.ExploreLive.{Estimates, Experiment, Finder, Results}
  embed_templates "improve/*"

  @impl true
  def update(assigns, socket) do
    previous = socket.assigns[:workspace]
    socket = assign(socket, assigns)

    if previous && Routing.source(previous) == Routing.source(assigns.workspace) do
      {:ok, socket}
    else
      # Replace and Undo invalidate the preview, but keep this search's
      # constraints independent of the saved Routes settings.
      socket = if socket.assigns[:job], do: cancel_async(socket, socket.assigns.job), else: socket
      fields = if previous, do: socket.assigns.form.params, else: defaults(assigns)
      {:ok, options} = parse(fields)
      {:ok, socket |> assign(job: nil, starting: starting_sets(assigns)) |> settings(fields, options)}
    end
  end

  defp defaults(%{saved_settings: %{} = fields}), do: fields

  defp defaults(assigns) do
    saved = Objective.primary(assigns.workspace.goals.data["primary"])
    default = if assigns.report.viper, do: :viper_opening, else: :life
    primary = if saved in [nil, :weighted], do: default, else: saved
    %{"primary" => to_string(primary), "refunds" => "5", "minimum_life" => "", "equipment" => "owned"}
  end

  defp starting_sets(assigns) do
    for set <- Explore.sets(assigns.workspace, assigns.at) do
      report =
        if set == assigns.set do
          assigns.report
        else
          {:ok, other} = Explore.report(assigns.current_scope, assigns.workspace, assigns.at, set)
          other
        end

      row = Improvement.summary(report)
      fields = if row.stats.life.status == :partial, do: missing_fields(report, :life), else: ""
      Map.put(row, :life_fields, fields)
    end
  end

  defp goals, do: List.keydelete(Objective.primary_options(), :weighted, 1)

  defp current_goals(starting) do
    Enum.filter(goals(), fn {_, key} -> key != :combat and Enum.any?(starting, &(&1.stats[key].status != :skill)) end)
  end

  defp settings(socket, fields, %{primary: key, minimum_life: minimum}) do
    baseline = Target.measure(socket.assigns.report, key)
    s = socket.assigns
    profile = if key == :combat, do: Estimates.profile(s.workspace, s.at, s.set)

    assign(socket,
      form: to_form(fields, as: :improve),
      profile: profile,
      missing: if(profile, do: not is_nil(profile.issue), else: not Safeguards.measured?(baseline)),
      below: below_minimum(socket.assigns.starting, minimum),
      primary: key,
      baseline: baseline,
      result: nil,
      selected: nil,
      error: if(minimum == :invalid, do: :invalid_life)
    )
  end

  defp below_minimum(sets, minimum) when is_integer(minimum) do
    for row <- sets,
        life = row.stats.life,
        not Safeguards.measured?(life) or life.value < minimum do
      status =
        cond do
          Safeguards.measured?(life) -> "#{life.value} life"
          row.life_fields != "" -> "life is unverified · Complete #{row.life_fields}"
          true -> "life is unverified"
        end

      "Set #{Results.numeral(row.set)} · #{status}"
    end
  end

  defp below_minimum(_, _), do: []

  @impl true
  def handle_event("cancel", _, %{assigns: %{job: job}} = socket) when not is_nil(job) do
    {:noreply, socket |> cancel_async(job) |> assign(job: nil)}
  end

  def handle_event(_, _, %{assigns: %{job: job}} = socket) when not is_nil(job), do: {:noreply, socket}

  def handle_event(event, %{"improve" => fields}, socket) when event in ["settings", "search"] and is_map(fields) do
    case parse(fields) do
      {:ok, options} ->
        fields = Map.take(fields, ~w(primary equipment refunds minimum_life supports))
        fields = if options.supports, do: fields, else: Map.delete(fields, "supports")
        send(self(), {:improve_settings, socket.assigns.at, socket.assigns.set, fields})
        socket = settings(socket, fields, options)

        if event == "search" and options.minimum_life != :invalid and not socket.assigns.missing do
          %{current_scope: scope, workspace: ws, at: at, set: set} = socket.assigns
          job = {:improve, make_ref()}

          {:noreply,
           socket |> assign(job: job) |> start_async(job, fn -> Explore.improve(scope, ws, at, set, options) end)}
        else
          {:noreply, socket}
        end

      :error ->
        {:noreply, assign(socket, error: :invalid, result: nil, selected: nil)}
    end
  end

  def handle_event("preview", %{"index" => index}, %{assigns: %{result: %{options: options}}} = socket) do
    case number(index) do
      i when is_integer(i) and i >= 0 and i < length(options) ->
        {:noreply, assign(socket, selected: Enum.at(options, i))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(job, {:ok, {:ok, data}}, %{assigns: %{job: job}} = socket) do
    {:noreply, assign(socket, job: nil, result: data, baseline: data.baseline, selected: List.first(data.options))}
  end

  def handle_async(job, {:ok, {:error, :stale}}, %{assigns: %{job: job}} = socket) do
    send(self(), :stale_equipment)
    {:noreply, assign(socket, job: nil)}
  end

  def handle_async(job, {:ok, {:error, reason}}, %{assigns: %{job: job}} = socket),
    do: {:noreply, assign(socket, job: nil, error: reason)}

  def handle_async(job, {:exit, _}, %{assigns: %{job: job}} = socket),
    do: {:noreply, assign(socket, job: nil, error: :interrupted)}

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp equipment_options do
    [{"Try owned items", :owned}, {"Keep equipped", :passives}, {"Also try one new unique", :upgrades}]
  end

  # A partially edited number must not stop the selects from updating.
  # Only a valid minimum (or blank) can be submitted to the search.
  defp parse(%{"primary" => primary, "refunds" => count, "minimum_life" => life, "equipment" => selection} = fields)
       when is_binary(life) and byte_size(life) <= 32 do
    key = Objective.primary(primary)
    refunds = number(count)
    equipment = Enum.find_value(equipment_options(), fn {_, key} -> if to_string(key) == selection, do: key end)

    if key not in [nil, :weighted] and refunds in 0..Respec.max_refunds() and not is_nil(equipment) do
      supports =
        case {key, fields["supports"]} do
          {:combat, "true"} -> true
          {:combat, "refit"} -> :refit
          _ -> false
        end

      {:ok,
       %{primary: key, refunds: refunds, minimum_life: minimum_life(life), equipment: equipment, supports: supports}}
    else
      :error
    end
  end

  defp parse(_), do: :error

  defp minimum_life(""), do: nil

  defp minimum_life(value) do
    case number(value) do
      n when n in 1..999_999 -> n
      _ -> :invalid
    end
  end

  defp number(value) when is_binary(value) and byte_size(value) <= 6 do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> :invalid
    end
  end

  defp number(_), do: :invalid

  defp label(:viper_opening), do: "One ordinary poison from the first stab against an unpoisoned enemy."

  defp label(:viper_limit),
    do: "Ordinary poison at full stacks. Attack speed and duration determine whether you can sustain them."

  defp label(_), do: "Estimated from your equipped items and allocated passives."

  defp issue(key, %{status: :partial}, report), do: issue(key, %{partial: true}, report)

  defp issue(key, %{partial: true}, report) do
    case missing_fields(report, key) do
      "" when key in [:viper_opening, :viper_limit] ->
        "This setup includes unverified support effects. Choose another goal or review your links in Skills."

      fields ->
        "Complete these rolls on your equipment. #{fields}. Use 0 only for absent bonuses that allow it."
    end
  end

  defp issue(key, value, _), do: Estimates.target_error(key, value.status)

  defp missing_fields(report, key) do
    Character.missing_inputs(report, key)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.map_join(" · ", fn {slot, labels} -> "#{Results.slot_name(slot)} (#{Enum.join(labels, ", ")})" end)
  end

  defp failure(:invalid_life), do: "Enter a whole number from 1 to 999,999 for minimum life, or leave it blank."
  defp failure(:unmatched), do: YapWeb.ExploreLive.ItemRules.message(:unmatched)

  defp failure(:invalid),
    do: "Choose a goal, 0 to #{Respec.max_refunds()} refunds and an optional positive life minimum."

  defp failure(:busy), do: "Another search is running. Try again when it finishes."
  defp failure(:saved_goals), do: "This snapshot conflicts with saved pins or exclusions. Review them in Routes first."

  defp failure(:over_budget),
    do: "This tree spends more points than your equipment level allows. Check your level or choose an earlier snapshot."

  defp failure({:target, _, :partial}), do: "Complete your equipment rolls or review unverified supports first."
  defp failure({:target, key, status}), do: Estimates.target_error(key, status)

  defp failure(reason) do
    if Estimates.combat_error?(reason),
      do: Estimates.target_error(:combat, reason),
      else: "The search was interrupted. Try again."
  end

  defp blocked(:equipment), do: "Item requirements would fail or become uncertain."

  defp blocked(reason) when reason in [:required_item, :excluded_item, :unmatched],
    do: YapWeb.ExploreLive.ItemRules.message(reason)

  defp blocked(:occupied), do: "This item is in the other hand. Both hands must change together."
  defp blocked(:weapon), do: "A skill would lose its usable weapon or verified damage."
  defp blocked(:grant), do: "A granted skill would be lost."
  defp blocked(:life), do: "Minimum life could not be verified or met."
  defp blocked(:combat), do: "This set’s saved player and ally damage could no longer be verified."
  defp blocked(:spirit), do: "Spirit would be disabled."
  defp blocked(:unknown), do: "The new value could not be verified."
  defp blocked(outcome), do: "Lost mechanic · " <> Mechanics.label(outcome)

  defp skipped(:identical), do: "Identical to the item already equipped."

  defp skipped(:vortex_rank),
    do: "Another Flame of Hope needs its own Blazing Vortex rank. Equip it and save its rank in Combat."

  defp skipped(:level), do: "Above your equipment level."
  defp skipped(:unverified), do: "Unverified item requirements or unique effects."

  defp title(%{kind: :equipment}, _), do: "Owned items only"
  defp title(%{kind: :combined}, _), do: "Owned items + passives"

  defp title(%{kind: :support, route: route}, _) do
    case route.trial.support.additions do
      [one] -> "With " <> one.name
      [_, _] -> "Two support changes"
    end
  end

  defp title(%{kind: :upgrade, route: route}, _) do
    new = Enum.find(route.trial.swaps, &is_nil(&1.instance))
    "With " <> new.summary.name
  end

  defp title(option, options) do
    if Enum.any?(options, &(&1.kind == :passives and &1.cost > option.cost)) do
      "Fewer refunds"
    else
      "Passives only"
    end
  end

  defp tested(result, "passives"), do: count(result.checked, "passive alternative")

  defp tested(result, _) do
    Enum.join(
      [count(result.checked, "passive alternative"), count(result.singles, "single swap"), count(result.pairs, "pair")],
      " · "
    )
  end

  defp count(1, name), do: "1 #{name}"
  defp count(n, name), do: "#{n} #{name}s"

  defp part(:without_support, %{route: %{trial: %{support: %{removed: [_ | _]}}}}), do: "Original supports"
  defp part(:without_support, _), do: "Without support"
  defp part(:support_only, _), do: "Socket changes only"
  defp part(:gear, %{kind: :support}), do: "Socket changes and items"
  defp part(:passives, %{kind: :support}), do: "Socket changes and passives"
  defp part(:gear, _), do: "Items on starting tree"
  defp part(:passives, _), do: "New tree with current items"

  defp part(slot, option) do
    suffix = if option.cost > 0, do: " on new tree", else: ""
    name = Results.slot_name(slot)

    if option.kind == :support do
      "Support and " <> String.downcase(name) <> suffix
    else
      name <> " only" <> suffix
    end
  end

  defp socket_options(profile) do
    single = if profile.room, do: [{"Try one open socket", "true"}], else: []
    [{"Keep existing links", "false"}] ++ single ++ [{"Try up to two changes, including replacements", "refit"}]
  end

  defp move(:tree), do: "Adjust passives"
  defp move({:add, _, name}), do: "Link " <> name
  defp move({:remove, _, name}), do: "Unlink " <> name
  defp move(slot), do: "Change " <> String.downcase(Results.full_slot_name(slot))

  defp move_tip({_, id, _}, revision), do: GameTips.gem(revision, id)
  defp move_tip(_, _), do: nil

  defp part_value(_, {:blocked, {reason, set}}), do: "Set #{Results.numeral(set)} · " <> blocked(reason)

  defp part_value(key, {:constrained, result, gaps}) do
    notes =
      for {reason, explanation} <- [below: "Below minimum life", unknown: "Life unverified"],
          sets = for({set, ^reason} <- gaps, do: "Set " <> Results.numeral(set)),
          sets != [] do
        explanation <> " on " <> Enum.join(sets, ", ")
      end

    Enum.join([Estimates.target_amount(key, result) | notes], " · ")
  end

  defp part_value(key, measurement), do: Estimates.target_amount(key, measurement)

  attr :sets, :list, required: true
  attr :title, :string, required: true

  attr :set, :string, required: true
  attr :allowance, :any, required: true
  attr :spent, :integer, default: nil

  defp companions(assigns) do
    ~H"""
    <div :if={@allowance || Enum.any?(@sets, & &1.companions)} id="improve-companions">
      <strong>{@title}</strong>
      <p :for={row <- @sets} :if={row.companions || (@allowance && row.set == @set)} class="hint">
        Set {Results.numeral(row.set)}
        <span :if={row.companions}>
          · Allows {if row.companions == :distinct, do: "one companion of each type", else: "two different companion types"}
        </span>
        <%= if @allowance && row.set == @set do %>
          <%= if @spent do %>
            · {@spent} of {@allowance} Spirit reserved in the replay
          <% else %>
            · {@allowance} available Spirit in saved Combat
          <% end %>
        <% else %>
          · {Experiment.spirit(row.spirit)} · Reservations unverified
        <% end %>
      </p>
    </div>
    """
  end

  defp gain(option) do
    result = Target.result(option.route)
    delta = result.after.value - result.before.value

    cond do
      result.after[:goal] == "survival" and result.after.max_hit == :immune ->
        "Ignores this hit"

      result.before[:goal] == "simple" ->
        "#{delta} fewer"

      result.before.value > 0 ->
        percent = 100 * delta / result.before.value
        if percent < 0.1, do: "Under 0.1% gain", else: "+#{Float.round(percent, 1)}%"

      true ->
        "+#{Estimates.amount(delta)}"
    end
  end

  defp losses(starting, selected) do
    sets = Enum.zip(starting, selected.sets)
    warnings = for {old, new} <- sets, warning <- new.warnings -- old.warnings, uniq: true, do: warning

    losses =
      for {old, new} <- sets,
          {name, key} <- goals(),
          before = old.stats[key],
          proposed = new.stats[key],
          Safeguards.measured?(before),
          Safeguards.measured?(proposed) and proposed.value < before.value,
          do:
            "Set #{Results.numeral(old.set)} · #{name} #{Estimates.target_amount(key, before)} → #{Estimates.target_amount(key, proposed)}"

    warnings ++ losses
  end

  defp uncertain(starting, selected) do
    for {old, new} <- Enum.zip(starting, selected.sets),
        {name, key} <- goals(),
        Safeguards.measured?(old.stats[key]) and not Safeguards.measured?(new.stats[key]),
        uniq: true,
        do: name
  end

  defp groups(options) do
    options
    |> Enum.with_index()
    |> Enum.chunk_by(fn {option, _} -> option.kind == :upgrade end)
    |> Enum.map(fn [{option, _} | _] = rows -> {option.kind == :upgrade, rows} end)
  end
end
