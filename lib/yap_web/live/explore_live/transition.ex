defmodule YapWeb.ExploreLive.Transition do
  use YapWeb, :live_component
  alias Yap.Explore
  alias YapWeb.ExploreLive.{Experiment, Results}
  alias YapWeb.ExploreLive.Transition.View
  alias YapWeb.GameTips

  embed_templates "transition/*"

  @impl true
  # A real input change remounts this component. If a form submission
  # raced an unrelated stash version, retry it with the refreshed guard.
  def update(%{workspace: ws} = assigns, %{assigns: %{workspace: old, pending: readings}} = socket)
      when ws.version != old.version and is_map(readings) do
    {:ok, socket |> assign(assigns) |> verify(readings)}
  end

  def update(assigns, socket) do
    socket = assign(socket, assigns)
    if Map.has_key?(socket.assigns, :check), do: {:ok, socket}, else: {:ok, start(socket)}
  end

  defp start(%{assigns: s} = socket) do
    %{workspace: ws, current_scope: scope, at: at, to: destination, set: set} = s

    socket
    |> assign(check: nil, error: nil, readings: %{}, pending: nil)
    |> start_async(:check, fn -> Explore.transition(scope, ws, at, destination, set) end)
  end

  @impl true
  def handle_async(:check, {:ok, {:ok, check}}, %{assigns: s} = socket) do
    view = View.build(s.workspace, check, s.references)
    {:noreply, assign(socket, check: check, view: view)}
  end

  def handle_async(:check, {:ok, {:error, :stale}}, socket) do
    send(self(), :stash_changed)
    {:noreply, assign(socket, error: "The equipment changed. Check the latest stash.")}
  end

  def handle_async(:check, {:ok, {:error, :busy}}, socket) do
    {:noreply, assign(socket, error: "Another search is running. Try again when it finishes.")}
  end

  def handle_async(:check, _, socket) do
    {:noreply, assign(socket, error: "Couldn’t check this transition. Review your item rules and try again.")}
  end

  @impl true
  def handle_event("retry", _, %{assigns: %{error: message}} = socket) when is_binary(message),
    do: {:noreply, start(socket)}

  def handle_event("spirit", %{"spirit" => fields}, %{assigns: %{check: %{} = check}} = socket) when is_map(fields) do
    readings =
      for id <- check.checks, row = fields[id], is_map(row), into: %{} do
        {id, %{total: number(row["total"]), cost: number(row["cost"])}}
      end

    {:noreply, verify(socket, readings)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp verify(%{assigns: s} = socket, readings) do
    values = Map.new(readings, fn {id, row} -> {id, {row.total, row.cost}} end)

    case Explore.check_spirit(s.current_scope, s.workspace, s.check, values) do
      {:ok, confirmed} ->
        assign(socket, readings: readings, check: confirmed, pending: nil, error: nil)

      _ ->
        send(self(), :stash_changed)
        assign(socket, pending: readings, error: "The build or stash changed. Check the latest version.")
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      assign(socket, error: "Couldn’t confirm the latest equipment. Please try again.")
  end

  defp number(value) when is_binary(value) and byte_size(value) in 1..5 do
    case Integer.parse(value) do
      {n, ""} when n >= 0 -> n
      _ -> nil
    end
  end

  defp number(_), do: nil
end
