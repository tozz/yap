defmodule Yap.Trees.Refresher do
  @moduledoc "Check upstream off the request path. Keep serving the last good export on failure."
  use GenServer
  alias Yap.Calculations.Mechanics.Coverage
  require Logger

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_) do
    if Application.get_env(:yap, :refresh_trees, false) and Phoenix.Endpoint.server?(:yap, YapWeb.Endpoint) do
      send(self(), :refresh)
      {:ok, {nil, true}}
    else
      :ignore
    end
  end

  @impl true
  def handle_info(:refresh, {previous, initial?}) do
    before = previous || Coverage.before_sync()
    # Upstreams publish independently. Retry incomplete artwork even on
    # cycles with no new catalogue or an unrelated tree import failure.
    refresh("Tree", fn -> Yap.Trees.sync!(history: true) end)
    refresh("Gem", &Yap.Gems.sync!/0)
    refresh("Gem scaling", &Yap.Gems.Scaling.sync!/0)
    refresh("Gear", &Yap.Gear.sync!/0)

    next =
      case Coverage.after_sync(before, all: initial?) do
        {:error, nil} -> {before, initial?}
        {_, pins} -> {pins, false}
      end

    refresh("Gem artwork", &Yap.Gems.Icons.sync!/0)
    refresh("Gear artwork", &Yap.Gear.Artwork.sync!/0)

    Process.send_after(self(), :refresh, :timer.hours(6))
    {:noreply, next}
  end

  defp refresh(label, sync) do
    for record <- sync.(), do: Logger.info("#{label} imported #{record.version} (#{record.revision})")
  rescue
    error -> Logger.warning("#{label} refresh failed, keeping published snapshots. #{Exception.message(error)}")
  end
end
