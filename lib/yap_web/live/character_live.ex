defmodule YapWeb.CharacterLive do
  use YapWeb, :live_view

  alias Yap.Calculations.{Grants, Squire}
  alias Yap.Calculations.Synergies.Recipes
  alias Yap.Explore.CharacterPlan.{Draft, Job, Searches, Style}
  alias YapWeb.CharacterLive.Options
  alias YapWeb.ExploreLive.{Encounter, ItemRules, Passives, RouteMap}

  embed_templates "character_live/*"

  @recovery_salt "character-draft"

  @impl true
  def mount(params, _, socket) do
    scope = socket.assigns.current_scope

    if connected?(socket) do
      Yap.Stash.Season.subscribe(scope)
      Searches.subscribe(scope)
    end

    with {:ok, draft} <- open(scope, params),
         {:ok, ctx} <- Draft.load(scope, draft) do
      {:ok,
       socket
       |> assign(
         page_title: "Plan a character",
         styles: [{"Choose a play style", ""} | Style.styles()],
         damage_options: [{"No preference", ""} | Style.damage()],
         encounters: for({key, label} <- Recipes.scenarios(), do: {label, to_string(key)}),
         job: nil,
         search_id: nil,
         requested_revision: params["revision"],
         kind: "skill",
         query: "",
         page: 0,
         identity_suffix: ""
       )
       |> reset_results()
       |> configure(ctx)}
    else
      _ ->
        {:ok, socket |> put_flash(:error, Options.message(:catalogue)) |> redirect(to: ~p"/builds")}
    end
  end

  defp open(scope, params) do
    case Searches.get(scope, params["search"]) do
      {:ok, job} -> {:ok, job.draft}
      _ -> Draft.open(scope, Map.get(params, "class", "Shadow"), params["revision"])
    end
  end

  @impl true
  def handle_params(%{"search" => id}, _, %{assigns: %{search_id: id}} = socket) when is_binary(id) do
    {:noreply, socket}
  end

  def handle_params(%{"search" => id}, _, socket) do
    scope = socket.assigns.current_scope
    socket = socket |> detach() |> reset_results()

    with {:ok, job} <- Searches.get(scope, id),
         {:ok, ctx} <- Draft.load(scope, job.draft) do
      socket = if socket.assigns.draft == job.draft, do: socket, else: configure(socket, ctx)
      socket = assign(socket, search_id: id)

      cond do
        socket.assigns.inventory_version == :unavailable -> {:noreply, retry(socket, :inventory)}
        job.version != socket.assigns.inventory_version -> {:noreply, retire_preview(socket, :stale)}
        Job.running?(job) -> {:noreply, follow(socket, job)}
        true -> {:noreply, completed(socket, job)}
      end
    else
      _ -> {:noreply, assign(socket, error: Options.message(:expired))}
    end
  end

  def handle_params(params, _, socket), do: {:noreply, assign(socket, requested_revision: params["revision"])}

  @impl true
  def handle_info({:search_progress, id, job}, %{assigns: %{job: {:directions, id}}} = socket) do
    {:noreply, update_search(socket, job)}
  end

  def handle_info({:search_progress, _, _}, socket), do: {:noreply, socket}

  def handle_info(:character_search_changed, %{assigns: s} = socket) do
    # The progress listener ends when results are ready. Keep watching for
    # expiry or another tab saving, discarding or replacing the preview.
    case s.search_id do
      nil ->
        {:noreply, refresh_resume(socket)}

      id ->
        case Searches.latest(s.current_scope) do
          %{id: ^id} -> {:noreply, socket}
          _ -> {:noreply, retire_preview(socket, :discarded)}
        end
    end
  end

  def handle_info(:stash_changed, socket) do
    s = socket.assigns
    socket = socket |> refresh_collection() |> refresh_resume()
    version = socket.assigns.inventory_version

    {:noreply,
     cond do
       version == s.inventory_version -> socket
       version == :unavailable -> retry(socket, :inventory)
       s.inventory_version == :unavailable -> assign(socket, error: nil, settings_error: nil)
       s.job || s.selected || s.fallback || s.issues != [] -> retire_preview(socket, :stale)
       true -> socket
     end}
  end

  def handle_info({:stage_edits, id, fields}, %{assigns: s} = socket) do
    if s.ticket && id == "character-progression-#{s.ticket}" do
      {:noreply, update(socket, :stage_edits, &Map.put(&1, s.selected.plan["id"], fields))}
    else
      {:noreply, socket}
    end
  end

  defp refresh_resume(%{assigns: %{resume: nil}} = socket), do: socket

  defp refresh_resume(%{assigns: s} = socket) do
    case Searches.latest(s.current_scope) do
      %{id: id} = latest when id == s.resume.id -> assign(socket, resume: latest)
      _ -> assign(socket, resume: nil, error: s.error || Options.message(:discarded))
    end
  end

  defp retire_preview(socket, reason) do
    s = socket.assigns
    socket = if reason == :discarded, do: leave(socket), else: discard(socket)
    retired = socket |> reset_results() |> assign(error: Options.message(reason))

    # Keep the alternative goal available after retiring a drop-only preview.
    # The fallback handler will rerun its search with the current inventory.
    if reason == :stale and not is_nil(s.fallback) and (is_nil(s.selected) or s.selected.optional) do
      assign(retired, fallback: s.fallback, ticket: Ecto.UUID.generate())
    else
      retired
    end
  end

  @impl true
  def handle_event("cancel", %{"search" => id}, %{assigns: %{search_id: id}} = socket) when is_binary(id) do
    {:noreply, socket |> discard() |> reset_results()}
  end

  def handle_event("finish", %{"search" => id}, %{assigns: %{job: {:directions, id}}} = socket) do
    Searches.finish(socket.assigns.current_scope, id)
    {:noreply, socket}
  end

  def handle_event(event, _, %{assigns: %{job: job}} = socket)
      when not is_nil(job) and event not in ~w(choose show-set inspect uninspect allocated), do: {:noreply, socket}

  def handle_event("recover-draft", _, %{assigns: %{search_id: id}} = socket) when is_binary(id), do: {:noreply, socket}

  # LiveView replays forms independently on reconnect. Recover one
  # account-bound draft, never a partial form, result or inventory.
  def handle_event("recover-draft", %{"token" => token}, socket) when is_binary(token) do
    scope = socket.assigns.current_scope
    requested = socket.assigns.requested_revision

    with {:ok, %Draft{} = saved} <-
           Phoenix.Token.decrypt(socket, @recovery_salt, token, max_age: 86_400),
         true <- is_nil(requested) or requested == saved.revision,
         draft = struct(Draft, Map.from_struct(saved)),
         {:ok, ctx} <- Draft.load(scope, draft),
         :ok <- Draft.validate(ctx) do
      recovered = socket |> reset_results() |> configure(ctx)

      {:noreply,
       assign(recovered, error: recovered.assigns.error || socket.assigns.error, resume: socket.assigns.resume)}
    else
      _ -> {:noreply, assign(socket, error: "Couldn’t restore your draft. Check your selections before planning.")}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, assign(socket, error: Options.message(:database))}
  end

  def handle_event("edit", _, socket),
    do: {:noreply, socket |> discard() |> reset_results() |> configure(context(socket))}

  def handle_event("settings", fields, socket), do: edit(socket, {:settings, Map.delete(fields, "mechanic")})

  def handle_event("generate", fields, socket), do: edit(socket, {:settings, Map.delete(fields, "mechanic")}, :run)

  def handle_event("fallback", %{"token" => token}, %{assigns: %{ticket: token, fallback: %{} = choice}} = socket)
      when is_binary(token) do
    case Draft.load(socket.assigns.current_scope, choice.draft) do
      {:ok, ctx} -> {:noreply, socket |> reset_results() |> configure(ctx) |> generate()}
      _ -> {:noreply, assign(socket, error: Options.message(:catalogue))}
    end
  end

  def handle_event("item-rule", params, socket), do: edit(socket, {:rule, ItemRules.action(params)})

  def handle_event("exclude", %{"slot" => slot, "token" => token}, %{assigns: %{ticket: token}} = socket)
      when is_binary(token) do
    case Enum.find(socket.assigns.targets, &(&1.slot == slot and &1.exact and not &1.required)) do
      nil -> {:noreply, socket}
      target -> edit(socket, {:rule, {:exclude, target.item.id}}, :run)
    end
  end

  def handle_event("search", %{"kind" => kind, "query" => query}, socket)
      when kind in ["skill", "focus", "passive", "goal"] and is_binary(query) and byte_size(query) <= 320 do
    {:noreply, socket |> assign(kind: kind, query: query, page: 0, preference_error: nil) |> search(context(socket))}
  end

  def handle_event("page", %{"dir" => dir}, socket) do
    s = socket.assigns

    page =
      cond do
        dir == "next" and s.more -> s.page + 1
        dir == "prev" and s.page > 0 -> s.page - 1
        true -> s.page
      end

    {:noreply, socket |> assign(page: page) |> search(context(socket))}
  end

  def handle_event("add", %{"key" => "grant:" <> _}, %{assigns: %{draft: %{ascendancy: nil}}} = socket) do
    {:noreply, assign(socket, preference_error: Options.message(:ascendancy))}
  end

  def handle_event("add", %{"kind" => kind, "key" => key} = params, socket)
      when is_binary(key) and byte_size(key) <= 160 do
    case kind do
      "focus" ->
        edit(socket, {:focus, key})

      "skill" ->
        case key do
          "grant:" <> _ -> edit(socket, {:grant, key, Map.get(params, "option", true)})
          _ -> edit(socket, {:skill, key})
        end

      "passive" ->
        edit(socket, {:pin, key, Map.get(params, "option", true)})

      "goal" ->
        if added?(kind, key, socket.assigns.draft) do
          {:noreply, socket}
        else
          edit(socket, {:weight, key, 5})
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("remove", %{"kind" => kind, "key" => key}, socket) do
    case kind do
      "focus" ->
        if added?(kind, key, socket.assigns.draft) do
          edit(socket, {:focus, ""})
        else
          {:noreply, socket}
        end

      "skill" ->
        edit(socket, {:remove_skill, key})

      "passive" ->
        edit(socket, {:unpin, key})

      "goal" ->
        edit(socket, {:weight, key, 0})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("weight", %{"weight" => weights}, socket) when is_map(weights) and map_size(weights) == 1 do
    [{key, text}] = Map.to_list(weights)

    if added?("goal", key, socket.assigns.draft) do
      value = Enum.find(1..10, &(to_string(&1) == text))
      edit(socket, {:weight, key, value})
    else
      {:noreply, socket}
    end
  end

  def handle_event("choose", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.directions, &(&1.id == id)) do
      nil -> {:noreply, recover_pick(socket, id)}
      %{index: index} when index == socket.assigns.index -> {:noreply, pick(socket)}
      option -> {:noreply, socket |> select(option.index) |> pick()}
    end
  end

  def handle_event("rename", %{"name" => names}, %{assigns: %{selected: %{}, ticket: ticket} = s} = socket)
      when is_map(names) do
    case names[ticket] do
      name when is_binary(name) and byte_size(name) <= 256 ->
        {:noreply, update(socket, :stage_edits, &put_in(&1, [s.selected.plan["id"], :name], name))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("progression", %{"ticket" => ticket}, %{assigns: %{ticket: ticket, selected: %{}}} = socket) do
    {:noreply, assign(socket, progression: not socket.assigns.progression)}
  end

  def handle_event(
        event,
        %{"id" => id, "set" => set} = params,
        %{assigns: %{selected: %{} = choice} = s} = socket
      )
      when event in ~w(allocated inspect uninspect show-set) and is_binary(id) and set in ~w(1 2) and
             (event == "show-set" or s.weapon_set == set) do
    # Until a version is picked the search can promote a new leader
    # between a render and a click. Only the search can restore that
    # earlier result. Never redirect a stale click to the new tree.
    socket =
      if event != "uninspect" and id != choice.plan["id"] and not s.picked and match?({:directions, _}, s.job) do
        recover_pick(socket, id)
      else
        socket
      end

    case socket.assigns do
      %{selected: %{plan: %{"id" => ^id}, swap: %{}}, progression: false} when event == "show-set" ->
        {:noreply, socket |> pick() |> show_set(set) |> project(nil)}

      %{selected: %{plan: %{"id" => ^id}}, weapon_set: ^set} ->
        {:noreply, preview_action(socket, event, params)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("save", %{"name" => names}, %{assigns: %{selected: %{} = choice} = s} = socket)
      when is_map(names) do
    case Searches.save(s.current_scope, s.search_id, choice, names[s.ticket]) do
      {:ok, id} -> {:noreply, redirect(socket, to: ~p"/builds/#{id}")}
      {:error, reason} -> {:noreply, assign(socket, error: Options.message(reason))}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, assign(socket, error: Options.message(:database))}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp preview_action(%{assigns: s} = socket, "allocated", _) do
    nodes = if is_nil(s.allocated), do: Options.allocated(context(socket), s.selected, s.weapon_set)
    socket |> pick() |> assign(allocated: nodes)
  end

  defp preview_action(%{assigns: %{selected: choice}} = socket, "inspect", %{"key" => key} = params)
       when is_binary(key) and byte_size(key) <= 20 do
    ctx = context(socket)
    passives = Passives.context(ctx.tree, ctx.draft.class, choice.plan, choice.goal)
    inspected = Passives.inspect_node(passives, key, choice.plan, socket.assigns.weapon_set)
    focus = if params["focus"] == "true" && inspected, do: inspected.socket
    socket = if inspected, do: pick(socket), else: socket
    project(socket, inspected, focus)
  end

  defp preview_action(socket, "uninspect", _), do: project(socket, nil)
  defp preview_action(socket, _, _), do: socket

  defp edit(socket, action, next \\ :edit) do
    s = socket.assigns

    case Draft.change(s.current_scope, s.draft, action) do
      {:ok, draft} ->
        {:ok, ctx} = Draft.load(s.current_scope, draft)

        case next do
          :edit -> {:noreply, socket |> discard() |> reset_results() |> configure(ctx)}
          :run -> {:noreply, socket |> reset_results() |> configure(ctx) |> generate()}
        end

      {:error, reason} when elem(action, 0) == :rule ->
        {:noreply, assign(socket, rules_error: reason)}

      {:error, reason}
      when elem(action, 0) == :settings and
             reason in [:socket, :priority, :ascendancy, :choice, :style, :weapon_choice, :form_choice] ->
        # A focused select keeps its client value through a normal patch.
        # Rebuild both linked controls when a pinned choice rejects the edit.
        {:noreply,
         assign(socket, identity_suffix: "-" <> Ecto.UUID.generate(), settings_error: Options.message(reason))}

      {:error, reason} when elem(action, 0) == :settings ->
        {:noreply, assign(socket, settings_error: Options.message(reason))}

      {:error, reason} ->
        {:noreply, assign(socket, preference_error: Options.message(reason))}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, assign(socket, error: Options.message(:database))}
  end

  defp context(socket) do
    {:ok, ctx} = Draft.load(socket.assigns.current_scope, socket.assigns.draft)
    ctx
  end

  defp refresh_collection(%{assigns: s} = socket) do
    {version, levels, stash, copy_labels} = collection(s.current_scope, s.draft)

    assign(socket,
      inventory_version: version,
      stash: stash,
      levels: levels,
      owned: MapSet.new(Map.keys(levels)),
      copy_labels: copy_labels
    )
  end

  defp collection(scope, draft) do
    inventory = Draft.preview_inventory(scope, draft)

    levels =
      for {_, item} <- inventory.items, reduce: %{} do
        levels ->
          level = item["required_level"] || 0
          Map.update(levels, item["item"], level, &min(&1, level))
      end

    {Draft.version(draft, inventory), levels, inventory.stash, Yap.Explore.Collection.labels(inventory.items)}
  rescue
    # Keep a recovered draft intact if the ownership labels can't load.
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:unavailable, %{}, nil, %{}}
  end

  defp settings_form(draft) do
    to_form(
      %{
        "class" => draft.class,
        "ascendancy" => draft.ascendancy || "",
        "style" => draft.style || "",
        "weapon" => draft.weapon || "",
        "form" => draft.form || "",
        "damage" => draft.damage || "",
        "scenario" => to_string(draft.scenario),
        "mana" => draft.mana,
        "recovery" => draft.recovery,
        "spirit" => draft.spirit,
        "beast_spirit" => draft.beast_spirit,
        "target_armour" => draft.target_armour,
        "squire_skill" => draft.squire_skill || "",
        "ritual_unlocked" => draft.ritual_unlocked,
        "level" => draft.level,
        "campaign" => draft.campaign,
        "ascendancy_points" => draft.ascendancy_points,
        "support_limit" => draft.support_limit,
        "use_owned" => draft.use_owned
      },
      as: nil
    )
  end

  defp configure(socket, %{draft: d} = ctx) do
    branches = ctx.tree.classes[d.class]["ascendancies"]
    {skills, pins} = Options.selections(ctx)
    {version, levels, stash, copy_labels} = collection(socket.assigns.current_scope, d)

    previous = socket.assigns[:draft]

    changed =
      previous && (previous.class != d.class or previous.ascendancy != d.ascendancy or previous.revision != d.revision)

    grants =
      cond do
        is_nil(d.ascendancy) ->
          []

        is_nil(previous) or changed or previous.gem_revision != d.gem_revision or
            previous.gear_revision != d.gear_revision ->
          Grants.options(ctx)

        true ->
          socket.assigns.grants
      end

    names = Map.new(branches, &{&1["id"], &1["name"]})
    forms = Style.forms(d.weapon, d.style)

    reset_page =
      changed || (previous && Map.take(previous, [:style, :weapon, :form]) != Map.take(d, [:style, :weapon, :form]))

    socket
    |> assign(
      draft: d,
      classes: Enum.sort(Map.keys(ctx.tree.classes)),
      limits: ctx.tree.limits,
      settings_form: settings_form(d),
      grants: grants,
      selected_focus: Options.focus(Map.put(ctx, :grants, grants)),
      weapons: [{"Any compatible weapon", ""} | Style.weapons(d.style)],
      forms: if(forms == [], do: [], else: [{"Any compatible form", ""} | forms]),
      portrait: Options.portrait(d.class, names[d.ascendancy]),
      squire_skills: [{"Suggest by level", ""} | GameTips.gem_options(d.gem_revision, Squire.options(ctx.gems))],
      recovery: Phoenix.Token.encrypt(socket, @recovery_salt, d),
      page: if(reset_page, do: 0, else: socket.assigns.page),
      branches: [{"Choose an Ascendancy", ""} | Enum.map(branches, &{&1["name"], &1["id"]})],
      branch_names: names,
      skills: skills,
      pins: pins,
      inventory_version: version,
      copy_labels: copy_labels,
      stash: stash,
      owned: MapSet.new(Map.keys(levels)),
      levels: levels,
      priorities: Options.weights(d.weights),
      settings_error: nil,
      preference_error: nil,
      rules_error: nil,
      error: if(version == :unavailable, do: Options.message(:inventory))
    )
    |> search(ctx)
  end

  defp search(socket, ctx) do
    s = socket.assigns
    {matches, more} = Options.matches(Map.put(ctx, :grants, s.grants), s.kind, s.query, s.page)
    assign(socket, matches: matches, more: more)
  end

  defp reset_results(socket) do
    assign(socket,
      selected: nil,
      exchange: nil,
      package: nil,
      picked: false,
      report: nil,
      resume: nil,
      references: %{},
      progression: false,
      stage_edits: %{},
      fallback: nil,
      choices: [],
      directions: [],
      groups: [],
      versions: [],
      differences: nil,
      weapon_set: "1",
      active_encounter: nil,
      active_branches: [],
      reservation: nil,
      targets: [],
      issues: [],
      inspected: nil,
      allocated: nil,
      error: nil,
      preview: nil,
      index: nil,
      ticket: nil,
      links: [],
      weights: []
    )
  end

  defp generate(%{assigns: %{inventory_version: :unavailable}} = socket), do: retry(socket, :inventory)

  defp generate(%{assigns: s} = socket) do
    case Searches.start(s.current_scope, s.draft, s.inventory_version) do
      {:ok, job} ->
        socket
        |> assign(search_id: job.id)
        |> follow(job)
        |> push_patch(to: ~p"/builds/plan?#{[search: job.id]}", replace: true)

      {:error, reason} ->
        retry(socket, reason)
    end
  end

  # Only the listener belongs to this LiveView. The server owns the
  # calculation even when every tab disconnects.
  defp follow(socket, job) do
    scope = socket.assigns.current_scope
    id = job.id
    listener = self()
    key = {:directions, id}

    socket
    |> assign(job: key)
    |> update_search(job)
    |> start_async(key, fn -> Searches.follow(scope, id, listener) end)
  end

  defp detach(socket) do
    job = socket.assigns.job
    socket = if job, do: cancel_async(socket, job), else: socket
    assign(socket, job: nil, search_id: nil)
  end

  defp discard(%{assigns: %{search_id: nil}} = socket), do: socket

  defp discard(%{assigns: s} = socket) do
    if connected?(socket), do: Searches.discard(s.current_scope, s.search_id)
    leave(socket)
  end

  # A failed subscription or collection read in one tab is not a request
  # to cancel work, and a rejected replacement leaves the old job intact.
  defp retry(socket, reason) when reason in [:style, :ascendancy, :weapon_choice, :form_choice, :priority] do
    assign(socket, settings_error: Options.message(reason))
  end

  defp retry(%{assigns: s} = socket, reason) do
    latest = Searches.latest(s.current_scope)

    error =
      case reason do
        :running when is_nil(latest) -> Options.message(:discarded)
        :running -> nil
        _ -> Options.message(reason)
      end

    socket
    |> leave()
    |> reset_results()
    |> assign(error: error, resume: latest)
  end

  defp leave(%{assigns: s} = socket) do
    socket = detach(socket)

    if s.search_id && connected?(socket) do
      push_patch(socket, to: ~p"/builds/plan?#{[class: s.draft.class, revision: s.draft.revision]}", replace: true)
    else
      socket
    end
  end

  @impl true
  def handle_async(job, response, %{assigns: %{job: job}} = socket) do
    socket = assign(socket, job: nil)

    case response do
      {:ok, {:ok, result}} ->
        socket = refresh_collection(socket)

        case socket.assigns.inventory_version do
          :unavailable -> {:noreply, retry(socket, :inventory)}
          version when version == result.version -> {:noreply, completed(socket, result)}
          _ -> {:noreply, retire_preview(socket, :stale)}
        end

      {:ok, {:error, :unavailable}} ->
        {:noreply, retire_preview(socket, :discarded)}

      _ ->
        {:noreply, retry(socket, :interrupted)}
    end
  end

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp completed(socket, %Job{status: :failed, reason: reason}), do: retire_preview(socket, reason)

  defp completed(socket, job) do
    socket = update_search(socket, job)

    if socket.assigns.selected do
      socket
    else
      assign(socket, ticket: Ecto.UUID.generate())
    end
  end

  # LiveView can process the next report before the click from the
  # previous render. Restore only a choice verified by this search.
  defp recover_pick(%{assigns: %{job: {:directions, search}} = s} = socket, id) do
    with :ok <- Searches.keep(s.current_scope, search, id),
         {:ok, job} <- Searches.get(s.current_scope, search),
         updated = update_search(socket, job),
         %{index: index} <- Enum.find(updated.assigns.directions, &(&1.id == id)) do
      updated |> select(index) |> assign(picked: true)
    else
      _ -> expired_pick(socket)
    end
  end

  defp recover_pick(socket, _), do: expired_pick(socket)

  defp expired_pick(socket) do
    put_flash(socket, :error, "That version has left the shortlist. Choose a version from the latest results.")
  end

  defp pick(%{assigns: %{job: nil}} = socket), do: assign(socket, picked: true)

  defp pick(%{assigns: s} = socket) do
    case Searches.keep(s.current_scope, s.search_id, s.selected.plan["id"]) do
      :ok -> assign(socket, picked: true)
      {:error, _} -> expired_pick(socket)
    end
  end

  defp update_search(%{assigns: s} = socket, job) do
    # A progress message can already be in the mailbox when the player
    # makes a selection. Use the retained view if that message lost it.
    job =
      if s.picked && s.selected && job.result &&
           not Enum.any?(job.result.choices, &(&1.plan["id"] == s.selected.plan["id"])) do
        case Searches.get(s.current_scope, job.id) do
          {:ok, latest} -> latest
          _ -> job
        end
      else
        job
      end

    report = job |> Map.take([:status, :elapsed, :progress, :reason]) |> Map.put(:finishable, Job.finishable?(job))
    socket = assign(socket, report: report)

    # A rejected challenger can provide the first useful comparison
    # without changing the displayed choice. Keep the existing tree
    # ticket, inspection and edited Combat assumptions intact.
    socket =
      if s.selected && is_nil(s.exchange) && report.progress.exchanges[s.selected.plan["id"]] do
        assign(socket, exchange: Options.exchange(context(socket), report, s.selected))
      else
        socket
      end

    case job.result do
      nil -> socket
      result -> show_choices(socket, result, job.kept)
    end
  end

  defp show_choices(%{assigns: s} = socket, result, kept) do
    choices = Enum.sort_by(result.choices, & &1.optional)
    socket = assign(socket, issues: result.issues, fallback: result.fallback)

    if choices == s.choices do
      socket
    else
      directions = Options.directions(context(socket), choices)

      socket =
        assign(socket,
          choices: choices,
          directions: directions,
          stage_edits: default_names(s.stage_edits, s.choices, choices)
        )

      index =
        cond do
          s.selected && (s.picked || s.inspected || s.allocated) ->
            current = Enum.at(s.directions, s.index)

            Enum.find_index(directions, &(&1.id == current.id)) ||
              Enum.find_index(directions, &(&1.family == current.family))

          is_nil(s.selected) and not is_nil(kept) ->
            Enum.find_index(directions, &(&1.id == kept.plan["id"]))

          true ->
            nil
        end

      socket = if is_nil(s.selected) and not is_nil(kept), do: assign(socket, picked: true), else: socket
      index = index || 0

      if index == s.index && Enum.at(choices, index) == s.selected do
        group_versions(socket, index)
      else
        selected = select(socket, index)

        if s.inspected && s.selected.plan["id"] == selected.assigns.selected.plan["id"] do
          choice = selected.assigns.selected
          ctx = context(selected)
          passives = Passives.context(ctx.tree, ctx.draft.class, choice.plan, choice.goal)

          project(
            selected,
            Passives.inspect_node(passives, s.inspected.socket, choice.plan, selected.assigns.weapon_set)
          )
        else
          selected
        end
      end
    end
  end

  # A stronger provider can change the suggested title while retaining
  # the selected preview ID. Never overwrite the player's own title.
  defp default_names(edits, prior, choices) do
    names = Map.new(prior, &{&1.plan["id"], &1.plan["name"]})

    Enum.reduce(choices, edits, fn choice, edits ->
      id = choice.plan["id"]
      previous = names[id]

      case edits[id] do
        %{name: ^previous} -> put_in(edits[id].name, choice.plan["name"])
        _ -> edits
      end
    end)
  end

  defp group_versions(socket, index) do
    {groups, versions, differences} = Options.groups(socket.assigns.directions, index)
    assign(socket, groups: groups, versions: versions, differences: differences)
  end

  defp select(socket, index) do
    choice = Enum.fetch!(socket.assigns.choices, index)
    ctx = context(socket)
    direction = Enum.fetch!(socket.assigns.directions, index)

    set =
      if socket.assigns.selected && socket.assigns.selected.plan["id"] == choice.plan["id"] do
        socket.assigns.weapon_set
      else
        "1"
      end

    socket
    |> group_versions(index)
    |> assign(
      index: index,
      selected: choice,
      progression: false,
      stage_edits: Map.put_new(socket.assigns.stage_edits, choice.plan["id"], %{name: choice.plan["name"]}),
      branch_tips: direction.branch_tips,
      exchange: Options.exchange(ctx, socket.assigns.report, choice),
      package: Options.package(ctx, socket.assigns.report, choice, socket.assigns.copy_labels),
      references: direction.references,
      ticket: Ecto.UUID.generate(),
      targets: Options.targets(ctx, choice),
      links: Options.skills(ctx, choice),
      weights: Options.weights(choice.goal.weights),
      error: nil
    )
    |> show_set(set)
    |> project(nil)
  end

  defp show_set(%{assigns: %{selected: choice}} = socket, set) do
    view = if set == "1", do: choice, else: choice.swap
    nodes = if socket.assigns.allocated, do: Options.allocated(context(socket), choice, set)

    assign(socket,
      weapon_set: set,
      active_encounter: view.encounter,
      active_branches: view.branches,
      reservation: Options.reservation(view.reservation, view.encounter),
      allocated: nodes
    )
  end

  defp project(socket, inspected, focus \\ nil) do
    s = socket.assigns
    assign(socket, inspected: inspected, preview: Options.preview(s.selected, inspected, s.index, focus, s.weapon_set))
  end

  defp added?("focus", key, d), do: key == Draft.target(d)

  defp added?("skill", "grant:" <> _ = target, d) do
    key = List.last(String.split(target, ":"))
    key == d.grant or is_map_key(d.pins, key)
  end

  defp added?("skill", id, d), do: id in d.skills
  defp added?("passive", id, d), do: is_map_key(d.pins, id)
  defp added?("goal", id, d), do: Enum.any?(d.weights, fn {key, _} -> to_string(key) == id end)
end
