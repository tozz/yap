defmodule YapWeb.CharacterLive do
  use YapWeb, :live_view

  alias Yap.Calculations.{Grants, Mechanics, Squire}
  alias Yap.Calculations.Synergies.Recipes
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft
  alias YapWeb.CharacterLive.Options
  alias YapWeb.ExploreLive.{Encounter, ItemRules, Passives, RouteMap}

  embed_templates "character_live/*"

  @recovery_salt "character-draft"

  @impl true
  def mount(params, _, socket) do
    scope = socket.assigns.current_scope
    if connected?(socket), do: Yap.Stash.Season.subscribe(scope)
    class = Map.get(params, "class", "Shadow")

    with {:ok, draft} <- Draft.open(scope, class, params["revision"]),
         {:ok, ctx} <- Draft.load(scope, draft) do
      mechanics = for {key, label, _} <- Mechanics.outcomes(), do: {label, to_string(key)}

      skills =
        for {key, label, id} <- Recipes.topics() do
          GameTips.option(label, "skill:#{key}", GameTips.gem(draft.gem_revision, id))
        end

      {:ok,
       socket
       |> assign(
         page_title: "Plan a character",
         classes: Enum.sort(Map.keys(ctx.tree.classes)),
         limits: ctx.tree.limits,
         directions_menu: [{"Suggest a direction", ""}, {"Skill sequences", skills}, {"Mechanics", mechanics}],
         encounters: for({key, label} <- Recipes.scenarios(), do: {label, to_string(key)}),
         job: nil,
         kind: "skill",
         query: "",
         page: 0,
         identity_suffix: ""
       )
       |> configure(ctx)
       |> reset_results()}
    else
      _ ->
        {:ok, socket |> put_flash(:error, Options.message(:catalogue)) |> redirect(to: ~p"/builds")}
    end
  end

  @impl true
  def handle_info(:stash_changed, socket) do
    s = socket.assigns
    {version, levels, stash} = collection(s.current_scope, s.draft)

    socket =
      cond do
        version == s.inventory_version -> socket
        version == :unavailable -> retire_preview(socket, :inventory)
        s.inventory_version == :unavailable -> assign(socket, error: nil)
        s.job || s.selected || s.fallback || s.issues != [] -> retire_preview(socket, :stale)
        true -> socket
      end

    {:noreply,
     assign(socket, inventory_version: version, stash: stash, levels: levels, owned: MapSet.new(Map.keys(levels)))}
  end

  def handle_info({:stage_edits, id, fields}, %{assigns: s} = socket) do
    if s.ticket && id == "character-progression-#{s.ticket}" do
      {:noreply, update(socket, :stage_edits, &Map.put(&1, s.index, fields))}
    else
      {:noreply, socket}
    end
  end

  defp retire_preview(socket, reason) do
    s = socket.assigns
    socket = if s.job, do: cancel_async(socket, s.job), else: socket
    retired = socket |> reset_results() |> assign(job: nil, error: Options.message(reason))

    # Keep the alternative goal available after retiring a drop-only preview.
    # The fallback handler will rerun its search with the current inventory.
    if reason == :stale and not is_nil(s.fallback) and (is_nil(s.selected) or s.selected.optional) do
      assign(retired, fallback: s.fallback, ticket: Ecto.UUID.generate())
    else
      retired
    end
  end

  @impl true
  def handle_event("cancel", _, %{assigns: %{job: job}} = socket) when not is_nil(job) do
    {:noreply, socket |> cancel_async(job) |> assign(job: nil)}
  end

  def handle_event(_, _, %{assigns: %{job: job}} = socket) when not is_nil(job), do: {:noreply, socket}

  # LiveView replays forms independently on reconnect. Recover one
  # account-bound draft, never a partial form, result or inventory.
  def handle_event("recover-draft", %{"token" => token}, socket) when is_binary(token) do
    scope = socket.assigns.current_scope
    revision = socket.assigns.draft.revision

    with {:ok, %Draft{revision: ^revision} = saved} <-
           Phoenix.Token.decrypt(socket, @recovery_salt, token, max_age: 86_400),
         draft = struct(Draft, Map.from_struct(saved)),
         {:ok, ctx} <- Draft.load(scope, draft),
         :ok <- Draft.validate(ctx) do
      {:noreply, socket |> reset_results() |> configure(ctx)}
    else
      _ -> {:noreply, assign(socket, error: "Couldn’t restore your draft. Check your selections before planning.")}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, assign(socket, error: Options.message(:database))}
  end

  def handle_event("edit", _, socket), do: {:noreply, socket |> reset_results() |> configure(context(socket))}

  def handle_event("settings", fields, socket), do: edit(socket, {:settings, fields})

  def handle_event("generate", fields, socket), do: edit(socket, {:settings, fields}, :run)

  def handle_event("fallback", %{"token" => token}, %{assigns: %{ticket: token, fallback: %{} = choice}} = socket)
      when is_binary(token) do
    {:ok, ctx} = Draft.load(socket.assigns.current_scope, choice.draft)
    socket = socket |> reset_results() |> configure(ctx)

    if socket.assigns.inventory_version == choice.inventory_version do
      {:noreply, socket |> assign(choices: [choice], directions: Options.directions(ctx, [choice])) |> select(0)}
    else
      {:noreply, generate(socket)}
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
      when kind in ["skill", "passive", "goal"] and is_binary(query) and byte_size(query) <= 320 do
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

  def handle_event("add", %{"kind" => kind, "key" => key} = params, socket) do
    case kind do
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
      "skill" -> edit(socket, {:remove_skill, key})
      "passive" -> edit(socket, {:unpin, key})
      "goal" -> edit(socket, {:weight, key, 0})
      _ -> {:noreply, socket}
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

  def handle_event("choose", %{"index" => text}, socket) do
    case Enum.find(socket.assigns.directions, &(to_string(&1.index) == text)) do
      nil -> {:noreply, socket}
      %{index: index} when index == socket.assigns.index -> {:noreply, socket}
      option -> {:noreply, select(socket, option.index)}
    end
  end

  def handle_event("rename", %{"name" => names}, %{assigns: %{selected: %{}, ticket: ticket} = s} = socket)
      when is_map(names) do
    case names[ticket] do
      name when is_binary(name) and byte_size(name) <= 256 ->
        {:noreply, update(socket, :stage_edits, &put_in(&1, [s.index, :name], name))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("progression", %{"ticket" => ticket}, %{assigns: %{ticket: ticket, selected: %{}}} = socket) do
    {:noreply, assign(socket, progression: not socket.assigns.progression)}
  end

  def handle_event("allocated", _, %{assigns: %{selected: %{} = choice, allocated: entries}} = socket) do
    nodes = if is_nil(entries), do: Options.allocated(context(socket), choice)
    {:noreply, assign(socket, allocated: nodes)}
  end

  def handle_event("inspect", %{"key" => key} = params, %{assigns: %{selected: %{} = choice}} = socket)
      when is_binary(key) and byte_size(key) <= 20 do
    ctx = context(socket)
    passives = Passives.context(ctx.tree, ctx.draft.class, choice.plan, choice.goal)
    inspected = Passives.inspect_node(passives, key, choice.plan, "1")
    focus = if params["focus"] == "true" && inspected, do: inspected.socket
    {:noreply, project(socket, inspected, focus)}
  end

  def handle_event("uninspect", _, %{assigns: %{selected: %{}}} = socket), do: {:noreply, project(socket, nil)}

  def handle_event("save", %{"name" => names}, %{assigns: %{selected: %{} = choice} = s} = socket)
      when is_map(names) do
    case CharacterPlan.save(s.current_scope, s.draft, choice, names[s.ticket]) do
      {:ok, id} -> {:noreply, redirect(socket, to: ~p"/builds/#{id}")}
      {:error, reason} -> {:noreply, assign(socket, error: Options.message(reason))}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, assign(socket, error: Options.message(:database))}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp edit(socket, action, next \\ :edit) do
    s = socket.assigns

    case Draft.change(s.current_scope, s.draft, action) do
      {:ok, draft} ->
        {:ok, ctx} = Draft.load(s.current_scope, draft)
        socket = socket |> reset_results() |> configure(ctx)
        {:noreply, if(next == :run, do: generate(socket), else: socket)}

      {:error, reason} when elem(action, 0) == :rule ->
        {:noreply, assign(socket, rules_error: reason)}

      {:error, reason} when elem(action, 0) == :settings and reason in [:socket, :priority, :ascendancy, :choice] ->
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

  defp collection(scope, draft) do
    inventory = Draft.preview_inventory(scope, draft)

    levels =
      for {_, item} <- inventory.items, reduce: %{} do
        levels ->
          level = item["required_level"] || 0
          Map.update(levels, item["item"], level, &min(&1, level))
      end

    {Draft.version(draft, inventory), levels, inventory.stash}
  rescue
    # Keep a recovered draft intact if the ownership labels can't load.
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:unavailable, %{}, nil}
  end

  defp settings_form(draft) do
    to_form(
      %{
        "class" => draft.class,
        "ascendancy" => draft.ascendancy || "",
        "mechanic" => Draft.target(draft),
        "scenario" => to_string(draft.scenario),
        "squire_skill" => draft.squire_skill || "",
        "ritual_unlocked" => draft.ritual_unlocked,
        "level" => draft.level,
        "campaign" => draft.campaign,
        "ascendancy_points" => draft.ascendancy_points,
        "use_owned" => draft.use_owned
      },
      as: nil
    )
  end

  defp configure(socket, %{draft: d} = ctx) do
    branches = ctx.tree.classes[d.class]["ascendancies"]
    {skills, pins} = Options.selections(ctx)
    {version, levels, stash} = collection(socket.assigns.current_scope, d)

    previous = socket.assigns[:draft]
    changed = previous && (previous.class != d.class or previous.ascendancy != d.ascendancy)

    grants =
      if is_nil(previous) or changed or previous.gem_revision != d.gem_revision or
           previous.gear_revision != d.gear_revision do
        Grants.options(ctx)
      else
        socket.assigns.grants
      end

    menu =
      grants
      |> Enum.reject(&(is_map_key(ctx.tree.choices["options"], &1.key) and not is_map_key(d.pins, &1.key)))
      |> Enum.chunk_by(& &1.branch)
      |> Enum.map(fn [first | _] = group ->
        {"#{first.ascendancy} skills", Enum.map(group, &Options.grant_option(ctx, &1))}
      end)

    socket
    |> assign(
      draft: d,
      settings_form: settings_form(d),
      grants: grants,
      mechanics: socket.assigns.directions_menu ++ menu,
      squire_skills: [{"Suggest by level", ""} | GameTips.gem_options(d.gem_revision, Squire.options(ctx.gems))],
      recovery: Phoenix.Token.encrypt(socket, @recovery_salt, d),
      page: if(changed, do: 0, else: socket.assigns.page),
      branches: [{"Suggest one", ""} | Enum.map(branches, &{&1["name"], &1["id"]})],
      branch_names: Map.new(branches, &{&1["id"], &1["name"]}),
      skills: skills,
      pins: pins,
      inventory_version: version,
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
      progression: false,
      stage_edits: %{},
      fallback: nil,
      choices: [],
      directions: [],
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

  defp generate(%{assigns: %{inventory_version: :unavailable}} = socket), do: socket

  defp generate(socket) do
    job = {:directions, make_ref()}
    %{draft: draft, current_scope: scope, inventory_version: version} = socket.assigns
    socket |> assign(job: job) |> start_async(job, fn -> CharacterPlan.generate(scope, draft, version) end)
  end

  @impl true
  def handle_async(job, result, %{assigns: %{job: job}} = socket) do
    socket = assign(socket, job: nil)

    case result do
      {:ok, {:ok, result}} ->
        ctx = context(socket)
        choices = Enum.sort_by(result.choices, & &1.optional)
        directions = Options.directions(ctx, choices)

        socket =
          assign(socket, choices: choices, directions: directions, issues: result.issues, fallback: result.fallback)

        if choices == [] do
          {:noreply, assign(socket, ticket: Ecto.UUID.generate())}
        else
          {:noreply, select(socket, 0)}
        end

      {:ok, {:error, reason}} ->
        {:noreply, assign(socket, error: Options.message(reason))}

      {:exit, _} ->
        {:noreply, assign(socket, error: Options.message(:interrupted))}
    end
  end

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp select(socket, index) do
    choice = Enum.fetch!(socket.assigns.choices, index)
    ctx = context(socket)
    direction = Enum.fetch!(socket.assigns.directions, index)

    socket
    |> assign(
      index: index,
      selected: choice,
      progression: false,
      stage_edits: Map.put_new(socket.assigns.stage_edits, index, %{name: choice.plan["name"]}),
      branch_tips: direction.branch_tips,
      references: direction.references,
      allocated: nil,
      ticket: Ecto.UUID.generate(),
      targets: Options.targets(ctx, choice),
      links: Options.skills(ctx, choice),
      weights: Options.weights(choice.goal.weights),
      error: nil
    )
    |> project(nil)
  end

  defp project(socket, inspected, focus \\ nil) do
    s = socket.assigns
    assign(socket, inspected: inspected, preview: Options.preview(s.selected, inspected, s.index, focus))
  end

  defp added?("skill", "grant:" <> _ = target, d) do
    key = List.last(String.split(target, ":"))
    key == d.grant or is_map_key(d.pins, key)
  end

  defp added?("skill", id, d), do: id in d.skills
  defp added?("passive", id, d), do: is_map_key(d.pins, id)
  defp added?("goal", id, d), do: Enum.any?(d.weights, fn {key, _} -> to_string(key) == id end)
end
