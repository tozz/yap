defmodule YapWeb.ExploreLive.Discover do
  use YapWeb, :live_component
  alias Yap.Explore
  alias Yap.Calculations.{Mechanics, Objective, Target}
  alias Yap.Explore.Comparison
  alias YapWeb.ExploreLive.{Estimates, Experiment, Finder, Results, Synergies}
  import YapWeb.ExploreLive.Results, only: [numeral: 1, slot_name: 1]
  embed_templates "discover/*"

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if Map.has_key?(socket.assigns, :discovery) do
      {:ok, socket}
    else
      {:ok, socket |> assign(discovery: nil, selections: %{}, error: nil, job: nil, comparison: nil) |> refresh()}
    end
  end

  defp refresh(%{assigns: %{outcome: :skills}} = socket), do: assign(socket, goal: :skills)

  defp refresh(socket) do
    s = socket.assigns

    case Explore.discover(s.current_scope, s.workspace, s.at, s.set, s.outcome, s.selections) do
      {:ok, data} ->
        assign(socket, discovery: data, current: data.current, goal: data.current.outcome, error: nil)

      _ ->
        assign(socket,
          goal: nil,
          error: "This snapshot could not be checked. Try another snapshot or reload the build."
        )
    end
  end

  @impl true
  def handle_event("cancel-comparison", _, %{assigns: %{job: job}} = socket) when not is_nil(job) do
    {:noreply, socket |> cancel_async(job) |> assign(job: nil)}
  end

  def handle_event(_, _, %{assigns: %{job: job}} = socket) when not is_nil(job), do: {:noreply, socket}

  def handle_event("back", _, socket), do: {:noreply, assign(socket, comparison: nil, shown: nil, differences: nil)}

  def handle_event("scenario", params, %{assigns: %{comparison: %{rows: rows}}} = socket) do
    scenario = Enum.find(scenarios(), &(to_string(&1) == params["scenario"]))
    index = params["index"]

    with %{options: [_ | _] = options} <- rows[scenario],
         n when is_integer(n) <- choice_index(options, index, socket.assigns.indices[scenario]) do
      {:noreply, show(socket, scenario, Map.put(socket.assigns.indices, scenario, n))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event(_, _, %{assigns: %{comparison: data}} = socket) when not is_nil(data), do: {:noreply, socket}
  def handle_event(_, _, %{assigns: %{discovery: nil}} = socket), do: {:noreply, socket}

  def handle_event("compare", %{"source" => source}, socket) do
    %{current_scope: scope, workspace: ws, at: at, set: set, goal: goal, selections: selections} = s = socket.assigns

    case Enum.find(s.discovery.items, &(to_string(&1.role) == source)) do
      nil ->
        {:noreply, socket}

      %{role: role, selected: %{value: choice}} ->
        job = {:compare, role, make_ref()}

        {:noreply,
         socket
         |> assign(job: job, error: nil)
         |> start_async(job, fn -> Explore.compare_item(scope, ws, at, set, goal, role, choice, selections) end)}
    end
  end

  def handle_event("choose-item", %{"choice" => choices}, socket) when is_map(choices) and map_size(choices) == 1 do
    s = socket.assigns
    [{role, value}] = Map.to_list(choices)

    with %{options: options} = item <- Enum.find(s.discovery.items, &(to_string(&1.role) == role)),
         true <- Enum.any?(options, &(&1.value == value)) do
      {:noreply, socket |> assign(selections: Map.put(s.selections, item.role, value)) |> refresh()}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("pin", %{"key" => key}, socket) do
    s = socket.assigns
    data = s.discovery

    if Enum.any?(data.passives, &(&1.key == key and &1.availability == :available)) do
      goal = data.objective
      goal = %{goal | pins: Map.put(goal.pins, key, true)}

      case Explore.save_goal(s.current_scope, s.workspace, s.at, goal) do
        {:ok, ws} ->
          send(self(), {:discovery_pin, ws.goals})
          {:noreply, socket}

        {:error, :stale} ->
          send(self(), :stale_equipment)
          {:noreply, socket}

        _ ->
          {:noreply, assign(socket, error: "Could not add that pin. Check the current goals in Routes.")}
      end
    else
      {:noreply, socket}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, assign(socket, error: "Could not save your pin. Please try again.")}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(job, {:ok, {:ok, comparison}}, %{assigns: %{job: job}} = socket) do
    scenario = if comparison.rows.with_item.options == [], do: :direct, else: :with_item
    indices = Map.new(scenarios(), &{&1, 0})

    {:noreply, socket |> assign(job: nil, comparison: comparison) |> show(scenario, indices)}
  end

  def handle_async(job, {:ok, {:error, :stale}}, %{assigns: %{job: job}} = socket) do
    send(self(), :stale_equipment)
    {:noreply, assign(socket, job: nil)}
  end

  def handle_async(job, {:ok, {:error, reason}}, %{assigns: %{job: job}} = socket) do
    {:noreply, assign(socket, job: nil, error: failure(reason))}
  end

  def handle_async(job, {:exit, _}, %{assigns: %{job: job}} = socket) do
    {:noreply, assign(socket, job: nil, error: "The comparison was interrupted. Try again.")}
  end

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp choice_index(_, nil, current), do: current
  defp choice_index(options, index, _), do: Enum.find(0..(length(options) - 1), &(to_string(&1) == index))

  defp show(socket, scenario, indices) do
    rows = socket.assigns.comparison.rows
    shown = Map.new(rows, fn {key, row} -> {key, Enum.at(row.options, indices[key])} end)

    differences =
      if shown.with_item && shown.without_item do
        Comparison.between(shown.without_item, shown.with_item)
      else
        []
      end

    assign(socket, indices: indices, scenario: scenario, shown: shown, differences: differences)
  end

  defp scenarios, do: [:current, :direct, :with_item, :without_item]

  defp comparison_metric(:weighted, shown) do
    if Enum.any?(shown, fn {_, option} -> is_number(option[:poison][:value]) end) do
      :viper_opening
    end
  end

  defp comparison_metric(primary, _), do: primary

  defp comparison_amount(metric, option) do
    case Target.result(option.route) do
      %{after: result} -> Estimates.target_amount(metric, result)
      nil when not is_nil(option.poison) and metric == :viper_opening -> Estimates.target_amount(metric, option.poison)
      nil -> "—"
    end
  end

  defp shared_error(%{with_item: %{error: error}, without_item: %{error: error}}), do: error
  defp shared_error(_), do: nil

  defp needs_equipment?({:target, _, reason}),
    do: reason in [:level, :main, :off, :weapon, :weapon_level, :unverified, :base, :damage, :provisional]

  defp needs_equipment?(_), do: false

  defp failure(:busy), do: "Another search is running. Please try again in a moment."

  defp failure(reason) when reason in [:required_item, :excluded_item, :unmatched, :drop_only],
    do: YapWeb.ExploreLive.ItemRules.message(reason)

  defp failure(:saved_goals), do: "This snapshot conflicts with saved goals. Check your targets in Routes."
  defp failure(:set_node), do: "A target belongs to a weapon set. Check the pins in Routes."
  defp failure(:set_limit), do: "The saved weapon sets exceed the point allowance."
  defp failure(:conflict), do: "A required passive depends on an excluded node."
  defp failure(:no_bonuses), do: "No available bonuses matched your priorities within this budget."
  defp failure({:target, key, reason}), do: Estimates.target_error(key, reason)
  defp failure({:passive_limit, cost}), do: "Needs #{cost.passive} shared points. #{cost.limit} available."

  defp failure({:ascendancy_limit, cost}),
    do: "Needs #{cost.ascendancy} Ascendancy points. #{cost.ascendancy_limit} available."

  defp failure(reason) do
    if Estimates.combat_error?(reason) do
      Estimates.target_error(:combat, reason)
    else
      "No valid path found. Check the saved goals and point allowances in Routes."
    end
  end

  defp variant(option) do
    label = Experiment.sources(option.verdict) || "No active source"

    if option.verdict.outcome == :three and option.kinship do
      "#{label} + Trusted Kinship"
    else
      label
    end
  end

  defp source_label(%{source: :blocked, verdict: verdict}) do
    if Mechanics.permits?(verdict), do: "Still active · #{Experiment.sources(verdict)}"
  end

  defp source_label(%{source: :incompatible}), do: nil

  defp source_label(option), do: Experiment.sources(option.verdict)

  defp notices(option) do
    trial = option.route.trial
    replan = trial.scenario in [:with_item, :without_item]

    # A replan may allow the mechanic precisely because another item is
    # still unusable. Show all blocked slots on the set being compared.
    equipment =
      for {set, %{blocked: blocked, already_blocked: existing}} <- Enum.sort(option.route.changes),
          {slot, reasons} <- Enum.sort(blocked),
          slot not in existing or
            (set == trial.set and (replan or match?(%{slot: ^slot}, trial.equip) or option.source == :incompatible)),
          do: "Set #{numeral(set)} · #{slot_name(slot)} · #{Enum.join(reasons, " ")}"

    skills =
      for {set, %{skills: changes}} <- Enum.sort(option.route.changes),
          skill <- changes,
          skill.weapon in [:missing, :unknown] do
        if skill.weapon == :missing do
          "Set #{numeral(set)} · #{skill.name} needs #{Enum.join(skill.requires, " or ")}."
        else
          "Set #{numeral(set)} · Check the weapon requirement for #{skill.name}."
        end
      end

    lost = for {set, loss} <- option.losses, do: "Set #{numeral(set)} · #{lost_permission(loss)}"
    equipment ++ skills ++ lost
  end

  defp lost_permission(:third), do: "Only two companion types remain."
  defp lost_permission(:uncertain_third), do: "A third companion type is unverified."
  defp lost_permission(:uncertain_second), do: "A second companion type is unverified."
  defp lost_permission(:uncertain_goal), do: "This mechanic is now unverified."
  defp lost_permission(:second), do: "Loses permission for multiple companion types."
  defp lost_permission(:goal), do: "Loses this mechanic."

  defp poison_setup(assigns) do
    ~H"""
    <%= cond do %>
      <% @status == :skill -> %>
        <p class="hint" id="poison-setup">
          To compare poison damage, add Viper Strike to Set {numeral(@set)} in Skills.
          Then enter its gem level and dagger damage in Equipment.
        </p>
      <% @status in [:level, :main, :off, :weapon, :unverified, :scaling, :blocked] -> %>
        <p class="hint" id="poison-setup">
          {Estimates.reason(@status)}
          <button :if={@status not in [:scaling, :blocked]} type="button" class="btn sm link" phx-click="equipment">
            My equipment
          </button>
        </p>
      <% @primary not in [:viper_opening, :viper_limit] -> %>
        <p class="hint" id="poison-setup">
          To optimize the tree for poison damage, choose a Viper Strike primary goal in
          <button type="button" class="btn sm link" phx-click="routes">Routes</button>
        </p>
      <% true -> %>
    <% end %>
    """
  end

  # The direct swap holds passives fixed. A replan can gain elemental
  # damage from its own passives even with a purely physical dagger.
  defp swap_effect(%{direct: %{route: %{trial: %{equip: %{equipped: true}}}}}),
    do: "Plaguefinger is already equipped. The direct swap keeps your current gloves."

  defp swap_effect(%{current: %{poison: before}, direct: %{source: :active, poison: current, goal: goal}})
       when before.status in [:known, :partial, :damage] and current.status in [:known, :partial, :damage] do
    change = current.value - before.value
    metric = if goal.primary == :viper_limit, do: "poison damage at the limit", else: "opening poison damage"

    effect =
      cond do
        change == 0 ->
          "The direct swap leaves estimated #{metric} unchanged."

        change > 0 ->
          "The direct swap adds #{Estimates.amount(change)}/s to estimated #{metric}."

        true ->
          "The direct swap reduces estimated #{metric} by #{Estimates.amount(-change)}/s."
      end

    physical =
      if change == 0 and current.elements == [] and current.value > 0 do
        "Physical and chaos already count. The starting hit includes no elemental damage in this estimate."
      end

    equipment =
      if before[:missing_equipment] || current[:missing_equipment] do
        "Missing attribute rolls could change which items are active."
      end

    supports =
      if before[:unverified_supports] || current[:unverified_supports] do
        "This partial estimate excludes unverified support effects."
      end

    [effect, limit_change(before, current), physical, equipment, supports]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp swap_effect(%{direct: %{source: :active}}),
    do: "Plaguefinger lets elemental hit damage count toward poison."

  defp swap_effect(shown), do: contrast(shown)

  defp limit_change(%{limit: limit}, %{limit: limit}), do: nil

  defp limit_change(before, current) do
    change = if before.provisional_limit or current.provisional_limit, do: "may change", else: "changes"
    "The ordinary poison limit #{change} from #{before.limit} to #{current.limit}."
  end

  defp same_passives(%{with_item: %{route: %{tree: tree}}, without_item: %{route: %{tree: tree}}}),
    do: "Both replans chose the same passives."

  defp same_passives(_), do: nil

  defp replan_effect(%{
         direct: %{poison: %{elements: []}},
         with_item: %{
           works?: true,
           poison: %{all_damage: true, elements: [_ | _] = types, status: status, sources: sources}
         }
       })
       when status in [:known, :partial] do
    case {types, sources} do
      {[type], [{_, name}]} ->
        "The replan adds #{type} damage through #{name}. Plaguefinger lets it count toward poison."

      _ ->
        "With Plaguefinger, the replanned tree also counts #{Enum.join(types, " and ")} damage."
    end
  end

  defp replan_effect(shown), do: same_passives(shown)

  defp contrast(%{with_item: nil}), do: "No replan found with the item."
  defp contrast(%{without_item: nil}), do: "No replan found without the item."

  defp contrast(%{with_item: a, without_item: b}) do
    cond do
      a.works? and b.works? -> point_difference(a.route.budget, b.route.budget)
      a.works? -> "Only the replan with the item has a working source."
      b.works? -> "The replan without the item has a working source. Check the item’s restrictions."
      a.verdict.blockers != [] -> hd(a.verdict.blockers)
      true -> "Neither replan resolved the requirements. Check the details below."
    end
  end

  defp point_difference(equipped, other) do
    costs = [{"shared", equipped.passive - other.passive}, {"Ascendancy", equipped.ascendancy - other.ascendancy}]

    changes =
      for {type, cost} <- costs, cost != 0 do
        direction = if cost < 0, do: "fewer", else: "more"
        unit = if abs(cost) == 1, do: "point", else: "points"
        "#{abs(cost)} #{direction} #{type} #{unit}"
      end

    case changes do
      [] -> "Both replans use the same number of points."
      _ -> "The replan with the item uses #{Enum.join(changes, " and ")}."
    end
  end

  defp groups do
    {companions, poison} = Enum.split(Mechanics.outcomes(), 2)
    [{nil, [{:skills, "Skill synergies", []}]}, {"Companions", companions}, {"Poison", poison}]
  end

  defp verdict(%{outcome: :all_hits} = verdict), do: Experiment.status(verdict)
  defp verdict(%{status: :blocked}), do: "Blocked in this set"
  defp verdict(%{status: :missing}), do: "No active source"
  defp verdict(%{status: :provisional}), do: "Requirements unverified"
  defp verdict(%{status: :conditional}), do: "Conditional"
  defp verdict(%{status: :allowed}), do: "Allowed in this set"

  defp detail(:two), do: "Each companion must be a different type. Check Spirit before summoning."
  defp detail(:three), do: "Combining two sources that allow two companions still leaves you at two."
  defp detail(:stack), do: "Extra capacity lets ordinary poisons overlap. Each hit still needs a way to poison."

  defp detail(:all_hits),
    do:
      "Physical and chaos damage already count. Plaguefinger lets fire, cold and lightning count too. The hit still needs to poison."

  defp detail(:necrotic),
    do: "Convert existing poison, reapply it on expiry or change the poison inflicted by a weapon."

  defp effect(:effigy), do: "Allows one companion of each type. Grants Azmerian Wolf and Discipline."
  defp effect(:fostering), do: "Allows two different companion types and adds 10–30 Spirit."
  defp effect(:snakebite), do: "Allows one extra poison and adds a chance to poison on hit."

  defp effect(:plaguefinger),
    do: "All hit damage contributes to poison magnitude. You cannot inflict elemental ailments."

  defp effect(:splinter), do: "Hits with this spear always inflict Necrotic Poison. You deal no elemental damage."
  defp effect(:escalating), do: "Supported hits can apply one extra poison with 20% less duration."
  defp effect(:viper), do: "With two daggers, the initial stab can inflict an extra poison."

  defp effect(:bite),
    do: "A dagger stab converts existing ordinary poisons to Necrotic Poison and refreshes their duration."

  defp effect(:volley),
    do: "Knives in a poisoned enemy spread the strongest poison as Necrotic Poison. Requires a dagger."

  defp passive_label(:pinned), do: "Pinned in Routes"
  defp passive_label(:excluded), do: "Excluded in Routes"
  defp passive_label(:set), do: "Assigned to a weapon set"
  defp passive_label(:mastery), do: "Set mastery · Master at Arms"
  defp passive_label(:conflict), do: "Review incompatible goals in Routes"
  defp passive_label(:full), do: "All pins in use"
  defp passive_label({:requires, branch}), do: "Requires #{branch}"

  defp skill_label(:active), do: "In this set"
  defp skill_label(:weapon), do: "Needs a compatible weapon"
  defp skill_label(:provisional), do: "Requirements or effects unverified"
  defp skill_label(:minion), do: "No linked player hit"
  defp skill_label(:no_chaos), do: "Chaos damage disabled"
  defp skill_label(:necrotic_only), do: "Only a Necrotic hit"
  defp skill_label(:dual), do: "Needs two daggers"
  defp skill_label(:absent), do: "Not in this set"

  defp ownership(%{equipped: true}), do: "Equipped"
  defp ownership(%{instance: nil}), do: "Hypothetical"
  defp ownership(_), do: "Owned"

  defp choice(option) do
    hand = slot_name(option.slot)

    case option do
      %{instance: nil} ->
        hand

      %{label: label, index: n} ->
        name = if label in [nil, ""], do: "Copy #{n}", else: "#{n} · #{label}"
        "#{name} · #{hand}"
    end
  end

  defp requirements(req) do
    attrs = for key <- [:str, :dex, :int], req[key] > 0, do: "#{req[key]} #{String.upcase(to_string(key))}"
    Enum.join(["Level #{req.level}" | attrs], " · ")
  end
end
