defmodule YapWeb.ExploreLive.Progression do
  use YapWeb, :live_component
  alias Yap.Explore
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Searches
  alias YapWeb.ExploreLive.{Results, RouteMap}
  alias YapWeb.ExploreLive.Progression.View
  alias YapWeb.CharacterLive.Options

  embed_templates "progression/*"

  # A different build can advance the stash version. Preserve the player's
  # text across that refresh, never the old proposal or its write guard.
  def draft_key(ws, at), do: {ws.plan["sequence"], ws.stash.id, ws.revision, ws.level, ws.goals.version, at}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if Map.has_key?(socket.assigns, :guide) do
      {:ok, socket}
    else
      {:ok, start(socket)}
    end
  end

  defp start(socket) do
    %{workspace: ws, character: character, at: at, current_scope: scope} = socket.assigns

    socket
    |> assign(guide: nil, error: nil, ticket: Ecto.UUID.generate())
    |> start_async(:progression, fn ->
      if character do
        CharacterPlan.progression(scope, character)
      else
        Explore.progression(scope, ws, at)
      end
    end)
  end

  @impl true
  def handle_async(:progression, {:ok, {:ok, guide}}, socket) do
    %{plan: plan, at: at} = socket.assigns
    titles = Map.new(Enum.with_index(guide.stages), fn {stage, i} -> {i, stage.snapshot["title"]} end)
    edits = socket.assigns[:edits] || %{}
    existing = plan["milestones"] || []
    position = if at == :current, do: length(existing), else: at
    positions = for {entry, i} <- Enum.with_index(existing), do: {"Before #{i + 1} · #{entry["title"]}", i}

    socket =
      socket
      |> assign(
        guide: guide,
        index: edits[:index] || 0,
        choice: edits[:choice] || titles,
        titles: edits[:titles] || titles,
        position: Map.get(edits, :position, position),
        name: edits[:name] || plan["name"],
        positions: positions ++ [{"After all milestones", length(existing)}],
        set: edits[:set] || "1"
      )
      |> display()

    {:noreply, socket}
  end

  def handle_async(:progression, {:ok, {:error, reason}}, socket), do: failure(socket, reason)
  def handle_async(:progression, _, socket), do: failure(socket, :interrupted)

  @impl true
  def handle_event("retry", _, %{assigns: %{error: error, guide: nil}} = socket) when not is_nil(error),
    do: {:noreply, start(socket)}

  def handle_event(_, _, %{assigns: %{guide: nil}} = socket), do: {:noreply, socket}

  def handle_event("stage", %{"index" => "next"}, %{assigns: %{view: %{successor: label}}} = socket)
      when is_binary(label) do
    {:noreply, socket |> assign(index: :next) |> display() |> remember()}
  end

  def handle_event("stage", %{"index" => value}, socket) do
    case parse(value) do
      index when is_integer(index) and index >= 0 and index <= length(socket.assigns.guide.stages) ->
        {:noreply, socket |> assign(index: index) |> display() |> remember()}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("map-set", %{"set" => set}, socket) do
    if set in socket.assigns.view.sets do
      {:noreply, socket |> assign(set: set) |> inspect_passive(nil) |> remember()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("inspect", %{"key" => key}, %{assigns: s} = socket) when is_binary(key) and byte_size(key) <= 16 do
    {:noreply, inspect_passive(socket, View.inspect_node(s.plan, s.view, s.set, key))}
  end

  def handle_event("uninspect", _, socket), do: {:noreply, inspect_passive(socket, nil)}

  def handle_event(event, %{"ticket" => ticket} = params, %{assigns: %{ticket: ticket} = s} = socket)
      when event in ~w(edit save) do
    with name when is_binary(name) and byte_size(name) <= 256 <- Map.get(params, "name", s.name),
         %{"title" => titles, "include" => keep} when is_map(titles) and is_map(keep) <- params,
         position when is_integer(position) and position >= 0 and position < length(s.positions) <-
           parse(params["position"]),
         true <-
           Enum.all?(Map.keys(s.titles), fn i ->
             key = to_string(i)
             is_binary(titles[key]) and byte_size(titles[key]) <= 256 and keep[key] in ~w(true false)
           end) do
      titles = Map.new(s.titles, fn {i, _} -> {i, titles[to_string(i)]} end)
      choice = Map.filter(titles, fn {i, _} -> keep[to_string(i)] == "true" end)

      socket = assign(socket, choice: choice, titles: titles, name: name, position: position, error: nil)
      socket = if choice != s.choice or position != s.position, do: display(socket), else: socket
      socket = remember(socket)
      if event == "save", do: save(socket), else: {:noreply, socket}
    else
      _ -> failure(socket, :selection)
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> failure(socket, :database)
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp remember(%{assigns: s} = socket) do
    fields = Map.take(s, [:choice, :titles, :index, :set])

    if s.character do
      send(self(), {:stage_edits, s.id, Map.put(fields, :name, s.name)})
    else
      send(self(), {:stage_edits, draft_key(s.workspace, s.at), Map.put(fields, :position, s.position)})
    end

    socket
  end

  defp save(%{assigns: %{character: %{} = character} = s} = socket) do
    case Searches.save(s.current_scope, s.search_id, character, s.name, {s.guide, s.choice}) do
      {:ok, id} -> {:noreply, redirect(socket, to: ~p"/builds/#{id}")}
      {:error, reason} -> failure(socket, reason)
    end
  end

  defp save(%{assigns: s} = socket) do
    case Explore.insert_progression(s.current_scope, s.workspace, s.guide, s.choice, s.position) do
      {:ok, {ws, undo}} ->
        send(self(), {:route_saved, ws, undo})
        {:noreply, socket}

      {:error, reason} ->
        failure(socket, reason)
    end
  end

  defp parse(value) when is_binary(value) and byte_size(value) <= 3 do
    case Integer.parse(value) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp parse(_), do: nil

  defp failure(%{assigns: %{workspace: %Explore{}, guide: guide}} = socket, :stale) do
    send(self(), if(guide, do: :milestones_stale, else: :stash_changed))
    {:noreply, assign(socket, error: :stale)}
  end

  defp failure(socket, reason), do: {:noreply, assign(socket, error: reason)}

  defp display(%{assigns: s} = socket) do
    destination = if s.at == :current, do: length(s.plan["milestones"] || []), else: s.at
    index = if s.index == :next and s.position == destination, do: length(s.guide.stages), else: s.index
    view = View.stage(s.plan, s.guide, index, s.choice, s.position)
    set = if s.set in view.sets, do: s.set, else: "1"
    socket |> assign(view: view, index: index, set: set) |> inspect_passive(nil)
  end

  defp inspect_passive(%{assigns: s} = socket, node) do
    assign(socket, inspected: node, preview: View.preview(s.plan, s.view, s.set, node, s.index))
  end

  defp message(:busy), do: "Another route search is running. Try again when it finishes."
  defp message(:no_stages), do: "Choose a more developed tree or add a skill before planning earlier milestones."
  defp message(:selection), do: "Choose at least one milestone to save."
  defp message(:position), do: "Choose where the milestones should go."
  defp message(:title), do: "Give each selected milestone a title of 1 to 60 characters."
  defp message(:milestone_limit), do: "A build can hold 100 milestones. Select fewer or make room in your build."
  defp message(reason), do: Options.message(reason)

  defp count(1, singular, _), do: "1 #{singular}"
  defp count(n, _, plural), do: "#{n} #{plural}"
end
