defmodule YapWeb.TreeControllerTest do
  use YapWeb.ConnCase, async: true

  test "a public URL identifies one immutable graph with matching local sprites", %{conn: conn} do
    for v <- Yap.Trees.versions() do
      response = conn |> put_req_header("accept-encoding", "gzip") |> get(~p"/trees/#{v.revision}/passives.json")
      assert get_resp_header(response, "content-encoding") == ["gzip"]
      assert get_resp_header(response, "cache-control") == ["public, max-age=31536000, immutable"]
      decoded = response |> response(200) |> :zlib.gunzip() |> JSON.decode!()
      assert decoded["revision"] == v.revision
      assert decoded["version"] == v.version
      assert decoded["nodes"]["28975"]["name"] == "Pure Power"
      assert map_size(decoded["nodes"]["16"]["arcs"]) > 0

      assert decoded["schema"] == 2
      assert decoded["grants"]["Abyssal Apparition"]["tags"] == "[Spell], [Trigger]"
      assert decoded["nodes"]["19530"]["stats"] == ["Grants Skill: <underline>{Bloodstalker}"]

      choices = conn |> get(~p"/trees/#{v.revision}/choices.json") |> json_response(200)
      assert choices["revision"] == v.revision
      assert map_size(choices["choices"]["options"]) == 16
      assert Enum.map(choices["choices"]["options"]["42416"], & &1["key"]) == ~w(59542 41875)
      assert choices["choices"]["owners"]["20051"] == "635"
      assert choices["choices"]["wisdom"]["effects"]["damage"] == "5% increased Damage"
      assert choices["choices"]["entwined"]["radius"] == %{"1.0.0c" => 966, "1.0.1" => 1260}[v.version]

      assert <<"RIFF", _::32, "WEBP", _::binary>> =
               conn |> get(~p"/trees/#{v.revision}/skills.webp") |> response(200)
    end
  end

  test "clients can explicitly decline gzip", %{conn: conn} do
    revision = hd(Yap.Trees.versions()).revision
    request = conn |> put_req_header("accept-encoding", "br, gzip;q=0") |> get(~p"/trees/#{revision}/passives.json")
    assert get_resp_header(request, "content-encoding") == []
    assert json_response(request, 200)["revision"] == revision
  end

  test "missing revisions never fall forward to a different graph", %{conn: conn} do
    sha = String.duplicate("a", 40)
    assert :error = Yap.Trees.fetch(sha)
    assert conn |> get(~p"/trees/#{sha}/passives.json") |> response(404)
    assert conn |> get(~p"/trees/#{hd(Yap.Trees.versions()).revision}/other") |> response(404)
  end
end
