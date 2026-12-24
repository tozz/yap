defmodule Yap.Trees.Importer do
  @moduledoc "Builds a self-contained passive tree and icon index from a single GGG commit."
  import Bitwise, only: [band: 2, bsr: 2]
  alias Yap.Trees.{Graph, Snapshot}

  defmodule InvalidExportError do
    defexception [:message]
  end

  @repository "grindinggear/poe2-skilltree-export"
  @api "https://api.github.com/repos/#{@repository}"
  @raw "https://raw.githubusercontent.com/#{@repository}"

  @page_size 100

  def commits! do
    Stream.unfold(1, fn
      :done ->
        nil

      page ->
        batch = get!("#{@api}/commits", params: [page: page, per_page: @page_size]) |> JSON.decode!()
        next = if length(batch) == @page_size, do: page + 1, else: :done
        {batch, next}
    end)
    |> Stream.concat()
    |> Stream.map(fn %{"sha" => revision, "commit" => commit} ->
      check!(Regex.match?(~r/^[0-9a-f]{40}$/, revision), "Invalid export revision")
      {:ok, timestamp, 0} = DateTime.from_iso8601(commit["committer"]["date"])

      %{
        revision: revision,
        version: commit["message"] |> String.split("\n") |> hd() |> String.trim() |> String.slice(0, 80),
        published_at: DateTime.truncate(timestamp, :second)
      }
    end)
  end

  def download!(%{revision: revision} = meta) do
    base = "#{@raw}/#{revision}"
    data = get!("#{base}/data.json")
    metadata = get!("#{base}/assets/skills.json")
    skills = get!("#{base}/assets/skills.webp")
    decode!(meta, data, metadata, skills)
  end

  defp grants(nodes) do
    for {_, %{"grantedSkill" => %{"typeLine" => name, "secDescrText" => description} = skill}} <- nodes,
        is_binary(description),
        into: %{} do
      tags = for %{"name" => "[" <> _ = tags, "values" => []} <- skill["properties"] || [], do: tags
      {name, %{description: description, tags: Enum.join(tags, ", ")}}
    end
  end

  # Bad data is local to this commit. Keep transport and database failures
  # outside this boundary so an outage stops the whole download loop.
  @doc "Validate a downloaded export and its matching skills atlas before publication."
  def decode!(meta, data, metadata, skills) do
    %{"frames" => frames, "meta" => %{"size" => %{"w" => width, "h" => height}}} = JSON.decode!(metadata)
    check!(map_size(frames) > 0, "Incomplete skills atlas")
    check!(webp_size!(skills) === {width, height}, "Mismatched skills atlas dimensions")

    for {name, frame} <- frames do
      [x, y, w, h] = rect(frame)
      check!(x + w <= width and y + h <= height, "Skills atlas frame out of bounds: #{name}")
    end

    tree = normalize!(JSON.decode!(data), frames)

    graph =
      tree
      |> Map.merge(Map.take(meta, [:revision, :version]))
      |> JSON.encode!()
      |> :zlib.gzip()

    struct!(Snapshot, Map.merge(meta, %{graph: graph, skills: skills}))
  rescue
    error -> raise InvalidExportError, Exception.message(error)
  end

  # Read dimensions without decoding pixels. RIFF pads odd chunk sizes.
  # VP8 and VP8L store 14 bits per axis. VP8L and VP8X store dimensions minus one.
  defp webp_size!(<<"RIFF", size::little-32, "WEBP", chunks::binary>>) when size == byte_size(chunks) + 4,
    do: image_size!(chunks, nil)

  defp webp_size!(_), do: raise(ArgumentError, "Invalid WebP header")

  defp image_size!(
         <<type::binary-4, size::little-32, data::binary-size(size), _::binary-size(rem(size, 2)), rest::binary>>,
         canvas
       ) do
    case {type, data} do
      {"VP8X", <<_::32, w::little-24, h::little-24>>} when is_nil(canvas) ->
        image_size!(rest, {w + 1, h + 1})

      {"VP8 ", <<tag::little-24, 0x9D, 1, 0x2A, w::little-16, h::little-16, _::8, _::binary>>} when band(tag, 1) == 0 ->
        frame_size!(canvas, {band(w, 0x3FFF), band(h, 0x3FFF)})

      {"VP8L", <<0x2F, bits::little-32, _::8, _::binary>>} when bsr(bits, 29) == 0 ->
        frame_size!(canvas, {band(bits, 0x3FFF) + 1, band(bsr(bits, 14), 0x3FFF) + 1})

      {"ANMF", <<_::48, w::little-24, h::little-24, _::32, frame::binary>>} when not is_nil(canvas) ->
        # Animated frames may occupy only part of the canvas.
        image_size!(frame, {w + 1, h + 1})
        canvas

      {kind, _} when kind not in ["VP8X", "VP8 ", "VP8L", "ANMF"] ->
        image_size!(rest, canvas)

      _ ->
        raise ArgumentError, "Invalid WebP frame"
    end
  end

  defp image_size!(_, _), do: raise(ArgumentError, "Incomplete WebP image")

  defp frame_size!(canvas, size) do
    check!(is_nil(canvas) or canvas == size, "Mismatched WebP canvas and frame dimensions")
    size
  end

  defp get!(url, opts \\ []) do
    case Req.get!(
           url,
           [decode_body: false, receive_timeout: 45_000, headers: [{"user-agent", "YAP-tree-importer"}]] ++ opts
         ) do
      %{status: 200, body: body} -> body
      %{status: code} when code in [404, 410] -> raise InvalidExportError, "Missing file at #{url}"
      %{status: code} -> raise "Tree import failed for #{url} (HTTP #{code})"
    end
  end

  def normalize!(%{"tree" => "Default", "nodes" => raw, "classes" => classes} = data, frames) do
    # The synthetic root and empty future-class sockets have no game ID.
    real = available_nodes(raw)
    arcs = arcs(data)

    nodes =
      Map.new(real, fn {key, node} ->
        check!(
          is_integer(node["skill"]) and to_string(node["skill"]) == key and is_number(node["x"]) and
            is_number(node["y"]),
          "Invalid position #{key}"
        )

        check!(Enum.all?(node["out"], &Map.has_key?(raw, &1)), "Broken connection at #{key}")
        out = Enum.filter(node["out"], &Map.has_key?(real, &1))

        normalized =
          node
          |> Map.take(~w(x y ascendancyId isAscendancyStart isMastery isKeystone isNotable
                         isJewelSocket isGenericAttribute isFree classStartIndex grantedPassivePoints
                         isMultipleChoiceOption isMultipleChoiceVariant isMultipleChoice unlockConstraint
                         isBlighted passivePointsGranted hideConnection))
          |> Map.merge(effect(node, frames))
          |> Map.put("out", out)
          |> Map.put("arcs", Map.take(Map.get(arcs, key, %{}), out))

        {key, normalized}
      end)

    starts = for {k, %{"classStartIndex" => indices}} <- nodes, i <- indices, into: %{}, do: {i, k}
    asc_starts = for {k, %{"isAscendancyStart" => true} = n} <- nodes, into: %{}, do: {n["ascendancyId"], k}

    roster =
      classes
      |> Enum.with_index()
      |> Enum.flat_map(fn {c, index} ->
        asc =
          for a <- c["ascendancies"], a["name"] not in [nil, ""], do: ascendancy!(a, c, asc_starts, data, frames)

        if asc == [] do
          []
        else
          overrides =
            Map.new(c["overridePairs"] || %{}, fn {source, key} ->
              replaced = Map.fetch!(data["skillOverrides"], to_string(key))
              {source, effect(replaced, frames)}
            end)

          [
            %{
              name: c["name"],
              start: Map.fetch!(starts, index),
              ascendancies: asc,
              base: %{"str" => c["base_str"], "int" => c["base_int"], "dex" => c["base_dex"]},
              overrides: overrides
            }
          ]
        end
      end)

    validate!(nodes, roster)

    used =
      for c <- classes,
          branch <- [c | c["ascendancies"]],
          {_, key} <- branch["overridePairs"] || %{},
          do: to_string(key)

    skills = Map.merge(grants(real), grants(Map.take(data["skillOverrides"] || %{}, used)))

    %{schema: 2, nodes: nodes, classes: roster, grants: skills, limits: %{quests: 24, ascendancy: 8, level: 100}}
  end

  defp available_nodes(raw) do
    # An absent ID on a real passive is an import error. Dropping that node
    # would silently sever paths and make an upgrade appear to remove it.
    Map.reject(raw, fn
      {"root", _} -> true
      {_, %{"name" => "", "icon" => "", "stats" => []} = node} -> is_nil(node["id"])
      _ -> false
    end)
  end

  # Alternate ascendancies replace effects at existing sockets. Infer the
  # parent from the exported pairs, never from a name or an ID suffix.
  defp ascendancy!(%{"id" => id, "name" => name} = asc, character, starts, data, frames) do
    case {starts[id], asc["overridePairs"]} do
      {nil, pairs} when is_map(pairs) and map_size(pairs) > 0 ->
        parents = MapSet.new(pairs, fn {source, _} -> data["nodes"][source]["ascendancyId"] end)
        check!(MapSet.size(parents) == 1, "Invalid parent for #{name}")
        [base] = MapSet.to_list(parents)

        check!(
          label?(base) and is_map_key(starts, base) and
            Enum.any?(character["ascendancies"], &(&1["id"] == base)),
          "Invalid parent for #{name}"
        )

        overrides =
          Map.new(pairs, fn {source, key} ->
            node = data["nodes"][source]
            alt = Map.fetch!(data["skillOverrides"], to_string(key))
            check!(node["isAscendancyStart"] != true and alt["ascendancyId"] in [nil, id], "Invalid socket for #{name}")
            value = effect(alt, frames)
            check!(value["sprite"] != nil, "Missing alternate icon for #{name}")
            {source, value}
          end)

        %{name: name, id: id, start: starts[base], base: base, overrides: overrides}

      {nil, _} ->
        raise ArgumentError, "Disconnected ascendancy #{name}"

      {start, _} ->
        %{name: name, id: id, start: start}
    end
  end

  defp validate!(nodes, roster) do
    # Reject partial exports before they can become the default.
    check!(map_size(nodes) > 4000 and length(roster) >= 8, "Incomplete class or passive data")

    check!(
      Enum.count(nodes, fn {_, n} -> n["isMastery"] || n["sprite"] != nil end) > map_size(nodes) * 0.95,
      "Incomplete passive artwork"
    )

    check!(length(Enum.uniq_by(roster, & &1.name)) == length(roster), "Duplicate classes")

    ascendancies = Enum.flat_map(roster, & &1.ascendancies)
    check!(MapSet.size(MapSet.new(ascendancies, & &1.id)) == length(ascendancies), "Duplicate ascendancy IDs")

    # Upgrades match the IDs after applying class and ascendancy overrides.
    branches = for c <- roster, %{overrides: pairs} <- c.ascendancies, do: Map.merge(c.overrides, pairs)

    for overrides <- [%{} | Enum.map(roster, & &1.overrides)] ++ branches do
      ids = MapSet.new(nodes, fn {key, node} -> Map.get(overrides, key, node)["id"] end)
      check!(MapSet.size(ids) == map_size(nodes) and Enum.all?(ids, &label?/1), "Invalid passive IDs")
    end

    links = Graph.links(nodes)

    for c <- roster do
      check!(label?(c.name), "Invalid class name")
      check!(Enum.all?(Map.values(c.base), &is_integer/1), "Invalid attributes for #{c.name}")
      check!(is_nil(nodes[c.start]["ascendancyId"]) and Map.has_key?(links, c.start), "Disconnected class #{c.name}")
    end

    starts =
      for a <- ascendancies do
        check!(label?(a.id) and label?(a.name), "Invalid ascendancy")
        check!(Map.has_key?(links, a.start), "Disconnected ascendancy #{a.name}")
        a.start
      end

    # All classes share one connected tree. Seeding every class start here
    # would let a detached cluster containing a start pass validation.
    reached = Graph.reachable(links, [hd(roster).start | starts])

    for {id, n} <- nodes, !n["isMastery"], not MapSet.member?(reached, id) do
      check!(is_nil(n["ascendancyId"]), "Disconnected ascendancy node #{id}")
      # Anointments, item sockets and campaign rewards are searchable references.
      check!(
        n["isBlighted"] == true or String.starts_with?(n["id"], ["QuestFlagRewardPassive", "voices_jewel_slot"]),
        "Disconnected passive node #{id}"
      )
    end
  end

  defp label?(value), do: is_binary(value) and String.trim(value) != ""

  defp check!(true, _), do: :ok
  defp check!(false, message), do: raise(ArgumentError, message)

  defp effect(node, frames) do
    grants = ~w(grantedPassivePoints grantedStrength grantedDexterity grantedIntelligence)
    check!(Enum.all?(grants, &is_integer(Map.get(node, &1, 0))), "Invalid grant at #{node["skill"]}")
    check!(is_list(node["stats"]) and Enum.all?(node["stats"], &is_binary/1), "Invalid effects at #{node["skill"]}")

    %{
      "id" => node["id"],
      "skill" => node["skill"],
      "name" => clean(node["name"]),
      "stats" => node["stats"],
      "sprite" => sprite(node, frames),
      "str" => node["grantedStrength"] || 0,
      "dex" => node["grantedDexterity"] || 0,
      "int" => node["grantedIntelligence"] || 0
    }
  end

  defp clean(text), do: Regex.replace(~r/\[(?:[^\]|]*\|)?([^\]]+)\]/, text, "\\1")

  defp sprite(%{"isMastery" => true}, _), do: nil

  defp sprite(node, frames) do
    tier =
      cond do
        node["isKeystone"] -> "keystone"
        node["isNotable"] -> "notable"
        true -> "normal"
      end

    frame = frames["#{tier}Active:#{node["icon"]}"] || frames["normalActive:#{node["icon"]}"]
    crop(node["icon"], rect(frame))
  end

  # This artwork has an empty strip above the shield in both atlas sizes.
  # Inset the sides symmetrically and keep the bottom of the source frame.
  defp crop("Art/2DArt/SkillIcons/passives/EnergyShieldNode.png", [x, y, w, h]) do
    inset = round(w * 0.08)
    [x + inset, y + 2 * inset, w - 2 * inset, h - 2 * inset]
  end

  defp crop(_, rect), do: rect

  defp rect(%{"frame" => %{"x" => x, "y" => y, "w" => w, "h" => h}})
       when is_integer(x) and is_integer(y) and is_integer(w) and is_integer(h) and x >= 0 and y >= 0 and w > 0 and
              h > 0,
       do: [x, y, w, h]

  defp rect(nil), do: nil
  defp rect(_), do: raise(ArgumentError, "Invalid skills atlas frame geometry")

  @doc "Resolves explicit curve centres and the default arcs between nodes on the same ring."
  def arcs(%{"nodes" => nodes} = data) do
    groups = Map.get(data, "groups", %{})

    Map.new(nodes, fn {key, node} ->
      connections = Map.new(node["connections"] || [], &{&1["to"], &1})

      curves =
        for other <- node["out"],
            center = arc_center(connections[other], node, nodes[other], groups),
            into: %{},
            do: {other, center}

      {key, curves}
    end)
  end

  # A centre takes precedence. A zero orbit without one forces a straight chord.
  defp arc_center(%{"orbitX" => x, "orbitY" => y}, _, _, _) when is_number(x) and is_number(y), do: [x, y]
  defp arc_center(%{"orbit" => 0}, _, _, _), do: nil

  defp arc_center(_, %{"group" => group, "orbit" => orbit}, %{"group" => group, "orbit" => orbit}, groups)
       when is_integer(orbit) and orbit > 0 do
    case groups[to_string(group)] do
      %{"x" => x, "y" => y} when is_number(x) and is_number(y) -> [x, y]
      _ -> nil
    end
  end

  defp arc_center(_, _, _, _), do: nil
end
