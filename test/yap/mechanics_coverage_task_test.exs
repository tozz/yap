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

  test "the review queue reconciles with the summary and includes the independent discovery check" do
    output = capture_io(fn -> Coverage.run(~w(--version 1.0.1 --json --queue)) end)
    report = JSON.decode!(output)
    refute Map.has_key?(report, "records")
    assert report["validation"]["status"] == "bundled"

    assert Enum.sort(Map.keys(report["checks"])) ==
             ~w(assassin blood_mage cloud_blast companions copied_beam copied_cone frenzy_disks frenzy_strikes ritualist sandblast squire timed_copy titan)

    assert report["checks"]["companions"] == %{"packs" => "connected", "boss" => "connected"}
    for {_, checks} <- report["checks"], do: assert(checks == %{"boss" => "connected", "packs" => "connected"})

    pending = Enum.group_by(report["queue"], & &1["kind"])

    for {kind, counts} <- report["inputs"] do
      rows = Map.get(pending, kind, [])
      assert counts["partial"] == Enum.count(rows, & &1["partial"])
      assert counts["recommended_pending"] == Enum.count(rows, & &1["recommend"])
      assert counts["total"] - counts["traced"] == Enum.sum_by(rows, &Enum.sum(Map.values(&1["pending"])))
    end

    assert Enum.any?(report["families"], &(&1["kind"] == "skill" and is_integer(&1["count"]) and &1["count"] > 1))
    refute Enum.any?(report["families"], &(&1["kind"] == "internal"))
    assert Enum.any?(report["families"], &(&1["kind"] == "unique" and &1["item_class"] == "Bow"))
    assert Enum.any?(report["families"], &(&1["kind"] == "unique" and &1["item_class"] == "Gloves"))
  end

  test "the short queue includes both passive pools and separates unique modifiers by item class" do
    output = capture_io(fn -> Coverage.run(~w(--version 1.0.1 --queue)) end)
    assert output =~ "Untraced · ascendancy ·"
    assert output =~ "Untraced · passive ·"
    assert output =~ "Untraced · unique ·"
    assert output =~ "recommended sources with gaps"
    refute output =~ "Metadata/"
  end

  test "details name effects and their conditions while gaps expose only stat identifiers and representative sources" do
    output = capture_io(fn -> Coverage.run(["--version", "1.0.1", "--json", "--details", "--gaps"]) end)
    report = JSON.decode!(output)
    assert %{"recognize" => recognized, "calculate" => calculated} = report["capabilities"]["passive"]
    assert is_integer(recognized) and is_integer(calculated) and recognized > calculated
    assert Enum.any?(report["gaps"], &(&1["kind"] == "support" and is_integer(&1["count"]) and &1["count"] > 1))
    assert Enum.any?(report["gaps"], &(&1["kind"] == "passive" and length(&1["samples"]) == 3))

    records = Map.new(report["records"], &{&1["key"], &1})
    link = records["unique:510"]["effects"]
    assert Enum.any?(link, &(&1["owner"] == "linked_ally" and &1["requires"] == ["ally_attack"]))
    assert Enum.any?(records["SupportGemImpendingDoomTwo"]["effects"], &(&1["triggers"] == ["curse_removed"]))
    assert Enum.any?(records["52121"]["effects"], &(&1["conditions"] == [%{"any" => ["glory", "attack"]}]))
    refute output =~ "mana_cost_permyriad_to_add"

    for record <- report["records"], effect <- record["effects"] do
      refute Map.has_key?(effect, "scaling")
      refute Map.has_key?(effect, "modifies")
    end
  end
end
