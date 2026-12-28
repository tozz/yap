defmodule YapWeb.TreeControllerTest do
  use YapWeb.ConnCase, async: true

  test "gem artwork is local, immutable and bound to the exact gem revision", %{conn: conn} do
    %{"1.0.0" => first, "1.0.1" => latest} = Yap.Gems.latest()

    for key <-
          ~w(SkillGemSpark SkillGemHeraldOfIce SupportGemAcceleration SupportGemRakiatasFlow SupportGemToxicResidue) do
      file = key <> ".webp"
      img = get(conn, ~p"/gems/#{latest}/icons/#{file}")
      assert get_resp_header(img, "content-type") == ["image/webp"]
      assert get_resp_header(img, "cache-control") == ["public, max-age=31536000, immutable"]
      assert get_resp_header(img, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(img, "set-cookie") == []
      assert <<"RIFF", _::32, "WEBP", _::binary>> = response(img, 200)
      assert img.resp_body == Yap.Gems.Icons.asset(latest, key)
    end

    for {version, file} <- [
          {first, "SupportGemToxicResidue.webp"},
          {latest, "SkillGemSpark.jpg"},
          {latest, "SkillGemSpark.webp.webp"},
          {String.duplicate("0", 40), "SkillGemSpark.webp"},
          {"invalid", "SkillGemSpark.webp"}
        ] do
      img = get(conn, ~p"/gems/#{version}/icons/#{file}")
      assert response(img, 404) == "Gem image unavailable"
      assert get_resp_header(img, "cache-control") == ["no-store"]
    end
  end

  test "gem URLs are public, revision-specific and immutable with or without gzip", %{conn: conn} do
    for {patch, revision} <- Yap.Gems.latest() do
      zipped = conn |> put_req_header("accept-encoding", "gzip") |> get(~p"/gems/#{revision}")
      assert get_resp_header(zipped, "content-encoding") == ["gzip"]
      assert get_resp_header(zipped, "cache-control") == ["public, max-age=31536000, immutable"]
      assert get_resp_header(zipped, "vary") == ["accept-encoding"]
      assert get_resp_header(zipped, "set-cookie") == []
      raw = conn |> get(~p"/gems/#{revision}") |> json_response(200)
      assert raw == zipped |> response(200) |> :zlib.gunzip() |> JSON.decode!()
      assert %{"revision" => ^revision, "patch" => ^patch, "gems" => %{"SkillGemSpark" => _}} = raw
    end

    for invalid <- ["invalid", String.duplicate("0", 40)] do
      assert conn |> get(~p"/gems/#{invalid}") |> response(404)
    end
  end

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
      refute Map.has_key?(choices["choices"], "grantTabs")

      current = conn |> get(~p"/trees/#{v.revision}/choices.json?v=3") |> json_response(200)
      assert current["revision"] == v.revision
      assert Map.delete(current["choices"], "grantTabs") == choices["choices"]
      tabs = current["choices"]["grantTabs"]
      assert [%{"name" => "Dreamer's Wrath", "description" => description}] = tabs["Herald of Chayula"]
      assert description =~ "on a living target"
      assert Enum.map(tabs["Apocalypse"], & &1["name"]) == ["Hailstorm", "Meteor", "Crash Lightning"]
      assert [%{"name" => "Ice Fragments"}] = tabs["Fragments Of The Past"]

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
