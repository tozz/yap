defmodule YapWeb.ExploreLive.SetPlanner do
  use YapWeb, :live_component
  alias Yap.Explore
  alias Yap.Explore.WeaponSets
  alias YapWeb.ExploreLive.Results
  import YapWeb.ExploreLive.Results, only: [numeral: 1, slot_name: 1]
  embed_templates "set_planner/*"

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if Map.has_key?(socket.assigns, :data) do
      {:ok, socket}
    else
      {:ok, socket |> assign(data: nil, job: nil) |> refresh(assigns.saved)}
    end
  end

  defp refresh(socket, settings) do
    s = socket.assigns
    settings = Map.put(settings, "focus", s.set)
    keep = settings["keep"]
    socket = socket |> reset() |> assign(error: nil, notice: nil, generation: Ecto.UUID.generate())

    case Explore.weapon_sets(s.current_scope, s.workspace, s.at, settings) do
      {:ok, data} ->
        options = Enum.filter(data.options, &(&1.set in [nil, s.set])) |> Enum.with_index()

        groups =
          for {kind, title} <- [chain: "Mechanics", tree: "Passives", skill: "Skills", equipment: "Owned equipment"],
              group = Enum.filter(options, fn {o, _} -> o.group == kind end),
              group != [],
              do: {title, group}

        assign(socket, data: data, options: options, groups: groups)

      {:error, :invalid} when is_binary(keep) and keep != "" ->
        cleared = refresh(socket, Map.put(settings, "keep", ""))

        if cleared.assigns.data && is_nil(cleared.assigns.error) do
          send(self(), {:set_settings, s.at, cleared.assigns.data.settings})
          assign(cleared, notice: "The ability you wanted to keep is no longer available. Choose a new one.")
        else
          cleared
        end

      {:error, reason} ->
        failure(socket, reason)
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> failure(socket, :database)
  end

  defp reset(socket) do
    socket = if socket.assigns.job, do: cancel_async(socket, socket.assigns.job), else: socket

    socket
    |> assign(job: nil, preview: nil, selected: nil, ticket: nil)
  end

  @impl true
  def handle_event("settings", values, socket) do
    settings = Map.take(values, ~w(1 2 3 points keep))
    socket = refresh(socket, settings)

    if socket.assigns.data && is_nil(socket.assigns.error) do
      send(self(), {:set_settings, socket.assigns.at, socket.assigns.data.settings})
    end

    {:noreply, socket}
  end

  def handle_event("retry", _, socket), do: {:noreply, refresh(socket, socket.assigns.saved)}

  def handle_event(
        "preview",
        %{"index" => index, "generation" => version},
        %{assigns: %{data: %{} = data, generation: version} = s} = socket
      ) do
    case Enum.find(s.options, fn {_, i} -> to_string(i) == index end) do
      {option, i} ->
        scope = s.current_scope
        workspace = s.workspace
        at = s.at
        job = {:preview_set, make_ref()}
        settings = data.settings
        action = option.action

        {:noreply,
         socket
         |> reset()
         |> assign(error: nil, job: job, selected: i)
         |> start_async(job, fn -> Explore.preview_sets(scope, workspace, at, settings, action) end)}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("close", _, socket), do: {:noreply, socket |> reset() |> assign(error: nil)}

  def handle_event(
        "copy",
        %{"ticket" => ticket, "name" => name},
        %{assigns: %{ticket: ticket, preview: %{copy?: true}} = s} = socket
      )
      when is_binary(ticket) and is_binary(name) do
    case Explore.copy_sets(s.current_scope, s.workspace, s.preview, name) do
      {:ok, id} -> {:noreply, socket |> reset() |> redirect(to: ~p"/builds/#{id}")}
      {:error, reason} -> {:noreply, socket |> assign(name: name) |> failure(reason)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, failure(socket, :database)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(job, {:ok, {:ok, proposal}}, %{assigns: %{job: job}} = socket) do
    title =
      case proposal.action do
        {action, _, _, _} when action in [:equip, :restrict] -> hd(proposal.swaps).name
        _ -> proposal.title
      end

    name = String.slice("#{socket.assigns.workspace.plan["class"]} · #{title}", 0, 60)
    {:noreply, assign(socket, job: nil, preview: proposal, ticket: Ecto.UUID.generate(), name: name)}
  end

  def handle_async(job, {:ok, {:error, reason}}, %{assigns: %{job: job}} = socket),
    do: {:noreply, socket |> assign(job: nil) |> failure(reason)}

  def handle_async(job, {:exit, _}, %{assigns: %{job: job}} = socket),
    do: {:noreply, socket |> assign(job: nil) |> failure(:failed)}

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp failure(socket, :stale) do
    send(self(), :stale_equipment)
    assign(socket, error: "This build changed. Reload it to check the sets again.")
  end

  defp failure(socket, :busy), do: assign(socket, error: "Another search is running. Try again when it finishes.")
  defp failure(socket, :unmatched), do: assign(socket, error: "Review unmatched entries in Item rules first.")
  defp failure(socket, msg) when is_binary(msg), do: assign(socket, error: msg)

  defp failure(socket, :invalid) when is_binary(socket.assigns.ticket),
    do: assign(socket, error: "Check the name. Use 1 to 60 characters.")

  defp failure(socket, _), do: assign(socket, error: "Could not check these weapon sets. Please try again.")

  defp group("shared"), do: "Shared"
  defp group(id), do: "Set #{numeral(id)}"
  defp names(ids), do: Enum.map_join(ids, ", ", &numeral/1)
  defp signed(value) when value > 0, do: "+#{value}"
  defp signed(value), do: to_string(value)
  defp hands(%{hands: []}), do: "No weapons equipped"
  defp hands(set), do: Enum.map_join(set.hands, " + ", &display_item/1)
  defp display_item(%{label: nil, name: name}), do: name
  defp display_item(item), do: "#{item.name} · #{item.label}"
  defp job_label(id), do: Enum.find_value(WeaponSets.jobs(), fn {label, key} -> if key == id, do: label end)
  defp change(%{after: nil} = p), do: "Refund #{p.name}"
  defp change(%{after: true} = p), do: "Add #{p.name}"
  defp change(p), do: "#{p.name} · #{String.upcase(p.after)}"
end
