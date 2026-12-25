defmodule Yap.NotesPrivacyTest do
  use Yap.DataCase, async: false

  import ExUnit.CaptureLog
  import Yap.UsersFixtures

  alias Yap.{Builds, Trees}
  alias Yap.Builds.Plan

  test "saving and sharing a guide keeps the text out of SQL debug logs" do
    scope = user_scope_fixture()
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    entry = %{"allocated" => %{}, "ascendancy" => nil, "title" => "Act 1", "notes" => "Private stage marker"}
    draft = Map.merge(Plan.new(tree, "Ranger", false), %{"notes" => "Private overview marker", "milestones" => [entry]})

    # Module logging is global, so this test runs synchronously.
    previous = Logger.get_module_level(Ecto.Adapters.SQL)
    Logger.put_module_level(Ecto.Adapters.SQL, :debug)

    on_exit(fn ->
      Logger.delete_module_level(Ecto.Adapters.SQL)
      for {module, level} <- previous, do: Logger.put_module_level(module, level)
    end)

    log =
      capture_log([level: :debug], fn ->
        assert {:ok, 1} = Builds.save(scope, draft)
        assert {:ok, _} = Builds.share(scope, draft["id"], 1, true)
      end)

    assert log =~ "INSERT INTO \"builds\""
    refute log =~ "Private overview marker"
    refute log =~ "Private stage marker"
  end
end
