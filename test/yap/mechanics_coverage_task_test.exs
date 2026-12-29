defmodule Yap.MechanicsCoverageTaskTest do
  use Yap.DataCase, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog

  alias Mix.Tasks.Yap.Mechanics.Coverage

  test "the JSON task emits a single report even with SQL debug logging enabled" do
    previous = Logger.get_module_level(Ecto.Adapters.SQL)
    Logger.put_module_level(Ecto.Adapters.SQL, :debug)

    on_exit(fn ->
      Logger.delete_module_level(Ecto.Adapters.SQL)
      for {module, level} <- previous, do: Logger.put_module_level(module, level)
    end)

    Logger.put_process_level(self(), :debug)
    assert capture_log([level: :debug], fn -> Yap.Gems.latest() end) =~ "gem_snapshots"

    log =
      capture_log([level: :debug], fn ->
        output = capture_io(fn -> Coverage.run(["--json", "--version", "1.0.0c"]) end)
        assert %{"pin" => %{"version" => "1.0.0c"}, "counts" => %{"skill" => _}} = JSON.decode!(output)
      end)

    refute log =~ "SELECT"
    assert Logger.get_process_level(self()) == :debug
  end

  test "a failed JSON lookup restores the caller's log level" do
    level = Logger.get_process_level(self())
    assert_raise Mix.Error, fn -> Coverage.run(["--json", "--version", "missing"]) end
    assert Logger.get_process_level(self()) == level
  end
end
