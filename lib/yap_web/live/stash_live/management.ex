defmodule YapWeb.StashLive.Management do
  use YapWeb, :live_component
  alias Yap.Stash.Rollover
  alias YapWeb.ExploreLive.Results

  embed_templates "management/*"

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign(step: :manage, review: nil, confirm_form: to_form(%{"name" => ""}, as: nil), error: nil)
     |> stream(:impacts, [])}
  end

  @impl true
  def handle_event("back", _, %{assigns: %{review: %Rollover{}}} = socket) do
    {:noreply, assign(socket, review: nil, error: nil)}
  end

  def handle_event("back", _, socket), do: {:noreply, assign(socket, step: :manage, error: nil)}

  def handle_event("confirm", params, %{assigns: %{review: %Rollover{} = review}} = socket) do
    case Rollover.confirm(socket.assigns.current_scope, review, params["name"]) do
      {:ok, stash} ->
        send(self(), {:season_saved, stash, success(review, stash)})
        {:noreply, socket}

      {:error, reason} ->
        failed(socket, reason)
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> failed(socket, :database)
  end

  def handle_event(_, _, %{assigns: %{review: %Rollover{}}} = socket), do: {:noreply, socket}

  def handle_event("start", _, socket),
    do: {:noreply, assign(socket, step: :start, setup_form: setup_form(""), error: nil)}

  def handle_event("rename", _, socket),
    do: {:noreply, assign(socket, step: :rename, setup_form: setup_form(socket.assigns.stash.name), error: nil)}

  def handle_event("activate", _, socket), do: preview(socket, :activate)
  def handle_event("transfer", _, socket), do: preview(socket, :transfer)
  def handle_event("wipe", _, socket), do: preview(socket, :wipe)

  def handle_event("review", %{"name" => name} = params, %{assigns: %{step: step}} = socket)
      when is_binary(name) and byte_size(name) <= 256 and step in [:start, :rename] do
    case {step, Map.get(params, "mode", "archive")} do
      {:rename, _} ->
        preview(assign(socket, setup_form: setup_form(name)), {:rename, name})

      {:start, mode} when mode in ~w(archive transfer wipe) ->
        preview(assign(socket, setup_form: setup_form(name, mode)), {:start, name, String.to_existing_atom(mode)})

      _ ->
        failed(socket, :invalid)
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp setup_form(name, mode \\ "archive"), do: to_form(%{"name" => name, "mode" => mode}, as: nil)

  defp preview(socket, operation) do
    case Rollover.preview(socket.assigns.current_scope, socket.assigns.stash, operation) do
      {:ok, review} ->
        builds = if review.mode == :wipe, do: Enum.filter(review.builds, &(&1.slots > 0)), else: review.builds

        {:noreply,
         socket
         |> assign(review: review, affected: length(builds), error: nil)
         |> stream(:impacts, display_builds(builds), reset: true)}

      {:error, reason} ->
        failed(socket, reason)
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> failed(socket, :database)
  end

  defp display_builds(builds) do
    revisions = MapSet.new(for b <- builds, a <- b.assignments, do: a.revision)

    catalogues =
      for pin <- Yap.Stash.snapshots(), MapSet.member?(revisions, pin.revision), into: %{} do
        {:ok, picker} = Yap.Gear.Picker.inventory(pin.patch, pin.revision)
        {pin.revision, {pin.label, picker.items}}
      end

    for build <- builds do
      assignments =
        for assignment <- build.assignments do
          {version, items} = catalogues[assignment.revision]
          item = get_in(items, [assignment.item, :summary])

          label =
            Enum.join(Enum.reject([item[:name] || "Unknown item", item[:variant], assignment.label], &is_nil/1), " · ")

          %{slot: Results.full_slot_name(assignment.slot), label: label, version: version}
        end

      %{build | assignments: assignments}
    end
  end

  defp failed(socket, reason) when reason in [:stale, :unavailable] do
    send(self(), :stale_equipment)
    {:noreply, socket}
  end

  defp failed(socket, reason), do: {:noreply, assign(socket, error: message(reason))}

  defp message(:name), do: "Enter a name of 1 to 40 visible characters."
  defp message(:duplicate), do: "A stash already uses that name. Choose another."
  defp message(:confirm_name), do: "Type the stash name exactly as shown to confirm the wipe."

  defp message(:full),
    do: "Standard would exceed 300 items in one Gear version. Archive this stash or remove spares from Standard first."

  defp message(:conflict), do: "Some copies already exist in Standard. Keep this stash as an archive."
  defp message(:empty), do: "This stash is already empty."
  defp message(:database), do: "Couldn’t save this change. Check your stash and try again."
  defp message(_), do: "This change isn’t available. Check the selected stash."

  defp success(%{mode: :rename}, saved), do: "Renamed this stash to #{saved.name}."
  defp success(%{mode: :activate}, saved), do: "New builds will use #{saved.name}."
  defp success(%{name: name}, _) when is_binary(name), do: "Started #{name} with an empty stash."
  defp success(%{mode: :transfer}, _), do: "Moved the stash and its builds to Standard."
  defp success(%{mode: :wipe}, saved), do: "Cleared all equipment in #{saved.name}."

  defp title(%{mode: :wipe}, _), do: "Wipe this stash?"
  defp title(%{mode: :transfer}, _), do: "Transfer to Standard?"
  defp title(%{mode: :activate}, _), do: "Make this stash active?"
  defp title(%{mode: :rename}, _), do: "Rename this stash?"
  defp title(%{mode: :archive}, _), do: "Start a new season?"
  defp title(nil, :start), do: "Start a new season"
  defp title(nil, :rename), do: "Rename stash"
  defp title(nil, :manage), do: "Manage stash"

  defp confirm(%{mode: :wipe, name: nil}), do: "Wipe stash"
  defp confirm(%{mode: :wipe}), do: "Wipe and start season"
  defp confirm(%{mode: :transfer, name: nil}), do: "Transfer to Standard"
  defp confirm(%{mode: :transfer}), do: "Transfer and start season"
  defp confirm(%{mode: :archive}), do: "Start season"
  defp confirm(%{mode: :activate}), do: "Make active"
  defp confirm(%{mode: :rename}), do: "Rename stash"

  defp modes(0), do: [{"Keep as an archive", "archive"}, {"Transfer to Standard", "transfer"}]
  defp modes(_), do: modes(0) ++ [{"Wipe all items", "wipe"}]

  defp items(1), do: "1 item"
  defp items(n), do: "#{n} items"
  defp slots(1), do: "1 slot"
  defp slots(n), do: "#{n} slots"
  defp builds(1), do: "1 build"
  defp builds(n), do: "#{n} builds"
end
