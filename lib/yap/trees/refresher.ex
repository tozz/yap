defmodule Yap.Trees.Refresher do
  @moduledoc "Check upstream off the request path. Keep serving the last good export on failure."
  use GenServer
  require Logger

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_) do
    if Application.get_env(:yap, :refresh_trees, false) and Phoenix.Endpoint.server?(:yap, YapWeb.Endpoint) do
      send(self(), :refresh)
      {:ok, nil}
    else
      :ignore
    end
  end

  @impl true
  def handle_info(:refresh, state) do
    try do
      for tree <- Yap.Trees.sync!(history: true), do: Logger.info("Imported tree #{tree.version} (#{tree.revision})")
    rescue
      error -> Logger.warning("Tree refresh failed, keeping published snapshots. #{Exception.message(error)}")
    end

    Process.send_after(self(), :refresh, :timer.hours(6))
    {:noreply, state}
  end
end
