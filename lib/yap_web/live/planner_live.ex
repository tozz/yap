defmodule YapWeb.PlannerLive do
  use YapWeb, :live_view

  alias Yap.{Builds, Gear, Gems, Trees}
  alias Yap.Builds.Plan
  alias Yap.Explore.CharacterPlan.Searches
  alias Yap.Gear.Picker
  alias Yap.Stash.Season
  alias YapWeb.PlannerComponents
  require Logger

  @portraits ~w(Sorceress Warrior Ranger Monk Witch Mercenary Huntress Druid Duelist Shadow)
  @attributes [{"Strength", "str"}, {"Dexterity", "dex"}, {"Intelligence", "int"}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Trees.subscribe()

      if socket.assigns.live_action == :library && socket.assigns.current_scope do
        Season.subscribe(socket.assigns.current_scope)
        Searches.subscribe(socket.assigns.current_scope)
      end
    end

    {:ok,
     socket
     |> catalog()
     |> assign(pending: nil, attributes: @attributes)
     |> stream_configure(:classes, dom_id: &("class-" <> String.downcase(&1["name"])))}
  end

  defp catalog(socket) do
    versions = Trees.versions()

    assign(socket,
      latest: hd(versions),
      versions: Map.new(versions, &{&1.revision, &1}),
      gems: Gems.latest(),
      gear: Gear.latest()
    )
  end

  @impl true
  def handle_info(:character_search_changed, %{assigns: %{live_action: :library}} = socket) do
    {:noreply, assign(socket, character_search: Searches.latest(socket.assigns.current_scope))}
  end

  def handle_info(:character_search_changed, socket), do: {:noreply, socket}

  def handle_info(:stash_changed, %{assigns: %{live_action: :library}} = socket) do
    {:noreply, library(socket)}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, put_flash(socket, :error, "Couldn’t refresh your builds. Reload to try again.")}
  end

  def handle_info(:stash_changed, socket), do: {:noreply, socket}

  def handle_info({kind, revision}, socket) when kind in [:gem_icons, :gear_icons] do
    if socket.assigns.live_action in [:edit, :shared] do
      event = if kind == :gem_icons, do: "gem-icons", else: "gear-icons"
      {:noreply, push_event(socket, event, %{revision: revision})}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:trees_changed, socket) do
    follow_latest? = socket.assigns.live_action == :choose and socket.assigns.revision == socket.assigns.latest.revision
    socket = catalog(socket)

    if follow_latest? and socket.assigns.revision != socket.assigns.latest.revision do
      {:noreply, choose(socket, socket.assigns.latest.revision, socket.assigns.selected["name"])}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_params(_, _, %{assigns: %{live_action: :choose}} = socket) do
    {:noreply,
     socket
     |> assign(page_title: "Yet Another Planner", pending: nil)
     |> choose(socket.assigns.latest.revision, "Sorceress")}
  end

  def handle_params(_, _, %{assigns: %{live_action: :library}} = socket) do
    {:noreply, socket |> assign(page_title: "My builds", pending: nil) |> library()}
  end

  def handle_params(%{"token" => token}, _, %{assigns: %{live_action: :shared}} = socket) do
    plan = Builds.shared(socket.assigns.current_scope, token)

    {:noreply,
     assign(socket,
       plan: plan,
       build_id: plan["id"],
       pending: nil,
       page_title: if(plan, do: "#{plan["name"]} · Shared build", else: "Link unavailable")
     )}
  end

  def handle_params(%{"id" => id}, _, %{assigns: %{live_action: :edit}} = socket) do
    plan =
      case socket.assigns.pending do
        %{"id" => ^id} = draft -> draft
        _ -> Builds.load(socket.assigns.current_scope, id)
      end

    {:noreply,
     assign(socket,
       plan: plan,
       build_id: id,
       pending: nil,
       page_title: if(plan, do: plan["name"], else: "Passive tree")
     )}
  end

  @impl true
  def handle_event("version", %{"revision" => revision}, %{assigns: %{live_action: :choose}} = socket) do
    if Map.has_key?(socket.assigns.versions, revision) do
      {:noreply, choose(socket, revision, socket.assigns.selected["name"])}
    else
      {:noreply, put_flash(socket, :error, "That tree is unavailable. Try another version.")}
    end
  end

  def handle_event("choose", %{"name" => name}, %{assigns: %{live_action: :choose}} = socket) do
    {:noreply, choose(socket, socket.assigns.revision, name)}
  end

  def handle_event(
        "start",
        %{"example" => "true"},
        %{assigns: %{live_action: :choose, example_available?: false}} = socket
      ) do
    {:noreply, put_flash(socket, :error, "Arc Stormweaver is unavailable on this tree. Choose another version.")}
  end

  def handle_event("start", params, %{assigns: %{live_action: :choose}} = socket) do
    {:ok, tree} = Trees.fetch(socket.assigns.revision)
    example? = params["example"] == "true"
    name = if example?, do: "Sorceress", else: socket.assigns.selected["name"]
    draft = Plan.new(tree, name, example?)
    {:noreply, socket |> assign(pending: draft) |> push_patch(to: ~p"/builds/#{draft["id"]}")}
  end

  def handle_event(
        event,
        %{"tree" => tree, "revision" => revision} = params,
        %{assigns: %{live_action: action}} = socket
      )
      when event in ~w(gear_search gear_items) and action in [:edit, :shared] do
    reply =
      with %{version: version} <- socket.assigns.versions[tree],
           {:ok, picker} <- Picker.fetch(version, revision) do
        case event do
          "gear_search" -> Picker.search(picker, params)
          "gear_items" -> Picker.details(picker, params)
        end
      else
        _ -> %{error: :invalid}
      end

    {:reply, reply, socket}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:reply, %{error: :unavailable}, socket}
  end

  def handle_event("save", %{"id" => id} = plan, %{assigns: %{build_id: id, live_action: :edit}} = socket) do
    {:reply, save(socket.assigns.current_scope, plan), socket}
  end

  def handle_event("share", params, %{assigns: %{live_action: :edit}} = socket) do
    {:reply, publish(socket.assigns, params), socket}
  end

  def handle_event("copy", %{"copy_id" => id}, %{assigns: %{live_action: :shared, plan: plan}} = socket)
      when is_map(plan) do
    # A recipient copies the full published snapshot, even during a milestone preview.
    name = plan["name"] |> String.codepoints() |> Enum.take(53) |> Enum.join()
    copy(socket, id, %{plan | "name" => name <> " (copy)"})
  end

  def handle_event("copy", %{"copy_id" => id} = plan, %{assigns: %{live_action: action}} = socket)
      when action in [:edit, :library] do
    copy(socket, id, plan)
  end

  def handle_event(_, _, socket), do: {:reply, %{error: :invalid}, socket}

  defp publish(%{current_scope: scope, build_id: id, plan: original}, params) do
    include_notes = match?(%{"include_notes" => true}, params)

    result =
      case params do
        %{"source" => "account", "sequence" => sequence} ->
          Builds.share(scope, id, sequence, include_notes)

        %{"source" => "device", "plan" => plan} when is_nil(scope) or is_nil(original) ->
          Builds.share_device(scope, id, plan, include_notes)

        _ ->
          {:error, :invalid}
      end

    case result do
      {:ok, token} -> %{path: ~p"/s/#{token}"}
      {:error, reason} -> %{error: reason}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      Logger.warning("Share creation failed (#{inspect(error.__struct__)})")
      %{error: :unavailable}
  end

  defp copy(socket, id, plan) do
    # Always create at sequence zero. Builds.save validates the UUID, rejects
    # collisions and recognizes an identical first revision after a lost reply.
    draft = Map.merge(plan, %{"id" => id, "sequence" => 0})

    source =
      case {socket.assigns, plan["id"]} do
        {%{live_action: :edit, build_id: build}, build} -> build
        _ -> nil
      end

    {:reply, save(socket.assigns.current_scope, draft, source), socket}
  end

  defp save(scope, plan, source \\ nil) do
    # Recovery and upgrade copies of a private build keep its stash. Resolve
    # that binding from the account, never from a submitted draft or share.
    result =
      case source && Season.for_build(scope, source) do
        nil -> Builds.save(scope, plan)
        stash -> Builds.save_copy(scope, plan, stash.id)
      end

    # A guide save can change the name, Gear version or Set III links
    # shown by My stash without writing an equipment collection.
    case Season.notify(result, scope) do
      {:ok, seq} -> %{sequence: seq, id: plan["id"]}
      {:error, reason} -> %{error: reason}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      Logger.warning("Build write failed (#{inspect(error.__struct__)})")
      %{error: :unavailable}
  end

  defp library(socket) do
    plans = Builds.list(socket.assigns.current_scope)

    socket
    |> assign(empty?: plans == [], character_search: Searches.latest(socket.assigns.current_scope))
    |> stream(:builds, plans, reset: true)
  end

  defp search_action(:queued), do: "Search queued"
  defp search_action(:running), do: "View search"
  defp search_action(:ready), do: "Review results"
  defp search_action(status) when status in [:failed, :stale], do: "Resume draft"

  defp choose(socket, revision, name) do
    {:ok, tree} = Trees.fetch(revision)

    roster =
      tree.classes
      |> Map.values()
      |> Enum.sort_by(fn c ->
        Enum.find_index(@portraits, &(&1 == c["name"])) || length(@portraits)
      end)

    selected = tree.classes[name] || tree.classes["Sorceress"] || hd(roster)
    sorceress = get_in(tree.classes, ["Sorceress", "ascendancies"]) || []
    example_available? = Enum.any?(sorceress, &(&1["id"] == "Sorceress1" and &1["name"] == "Stormweaver"))

    socket
    |> assign(revision: revision, selected: selected, example_available?: example_available?)
    |> stream(:classes, roster, reset: true)
  end

  defp share_action(:edit), do: {"share-build", "Share", "fa-light-share-nodes"}
  defp share_action(:shared), do: {"copy-shared", "Save a copy", "fa-light-copy"}

  defp version_options(versions, latest) do
    labels = Enum.frequencies_by(Map.values(versions), & &1.version)

    versions
    |> Map.values()
    |> Enum.sort_by(& &1.published_at, {:desc, DateTime})
    |> Enum.map(fn v ->
      title =
        if labels[v.version] > 1 do
          "#{v.version} · #{String.slice(v.revision, 0, 8)}"
        else
          v.version
        end

      label = if v.revision == latest.revision, do: "#{title} · Latest", else: title
      {label, v.revision}
    end)
  end

  defp portrait(name) when name in @portraits, do: ~p"/images/yap/#{String.downcase(name) <> ".webp"}"
  defp portrait(_), do: ~p"/images/yap/mural.webp"

  defp affinities(character) do
    for {label, key} <- @attributes, character["base"][key] > 7, do: String.slice(label, 0, 3) |> String.upcase()
  end
end
