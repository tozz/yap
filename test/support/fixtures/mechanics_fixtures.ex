defmodule Yap.MechanicsFixtures do
  @moduledoc """
  Read-only baselines for the bundled exports. Edited inputs, partial
  releases and synchronization tests still use Catalogue.scan/5 or load/1
  directly, even when a test keeps the original revision on a modified row.
  """
  alias Yap.{Gear, Gems, Trees}
  alias Yap.Calculations.Mechanics.{Catalogue, Release}

  @versions ~w(1.0.1 1.0.0c)

  # A filtered comprehension would silently skip a missing export.
  def versions, do: required(Trees.versions())
  def pins, do: required(Catalogue.pins())

  defp required(entries) do
    by_version = Enum.group_by(entries, & &1.version)
    Enum.flat_map(@versions, &Map.fetch!(by_version, &1))
  end

  def pin(version \\ "1.0.1"), do: Enum.find(pins(), &(&1.version == version))

  def sample do
    pin = pin()
    {:ok, tree} = Trees.fetch(pin.tree)
    {:ok, gear} = Gear.fetch(pin.gear)
    {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)
    {pin, tree, gems, gear, scaling(pin)}
  end

  def baseline(pin \\ pin()), do: shared(pin, :catalogue, fn -> Catalogue.load(pin) end)
  def scaling(pin), do: shared(pin, :scaling, fn -> Gems.Scaling.snapshot(pin.gems) end)

  # A single immutable term avoids copying tens of megabytes to each
  # test process. Only the two shipping pins are shared in this test VM.
  defp shared(pin, kind, load) do
    true = Release.bundled?(pin)
    key = {__MODULE__, pin, kind}

    if is_nil(:persistent_term.get(key, nil)) do
      :global.trans(
        {key, self()},
        fn ->
          if is_nil(:persistent_term.get(key, nil)) do
            :persistent_term.put(key, load.())
          end
        end,
        [node()]
      )
    end

    :persistent_term.get(key)
  end
end
