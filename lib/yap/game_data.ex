defmodule Yap.GameData do
  @moduledoc "Shared release discovery and pinned source files for PoE 2 game data."

  @repo "repoe-fork/poe2"
  @pob "PathOfBuildingCommunity/PathOfBuilding-PoE2"
  @first ~U[2026-12-17 03:02:03Z]

  def repository(:repoe), do: @repo
  def repository(:pob), do: @pob

  def plain(text) do
    text
    |> String.replace(~r/\[(?:[^\]|]+\|)?([^\]]+)\]/, "\\1")
    |> String.replace(~r/<\w+>\{([^}]+)\}/, "\\1")
  end

  def patch(version) do
    case Regex.run(~r/\A(\d+\.\d+\.\d+)[a-z]?\z/, version) do
      [_, patch] -> patch
      _ -> nil
    end
  end

  def releases! do
    commits(@repo, "data")
    |> Stream.take_while(&(DateTime.compare(&1.published_at, @first) != :lt))
    |> Stream.flat_map(fn commit ->
      case release(commit) do
        nil -> []
        release -> [release]
      end
    end)
  end

  def release(%{message: message} = commit) do
    case Regex.run(~r/\A(?:\[skip ci\] )?Export ((\d+\.\d+\.\d+)(?:\.\d+)*)\z/, message) do
      [_, version, patch] -> commit |> Map.drop([:message]) |> Map.merge(%{version: version, patch: patch})
      _ -> nil
    end
  end

  def commits(repository, path) do
    Stream.unfold(1, fn
      :end ->
        nil

      page ->
        url = "https://api.github.com/repos/#{repository}/commits"
        entries = get!(url, params: [page: page, per_page: 100, path: path]) |> JSON.decode!()
        next = if length(entries) == 100, do: page + 1, else: :end
        {entries, next}
    end)
    |> Stream.concat()
    |> Stream.map(fn %{"sha" => revision, "commit" => commit} ->
      true = Regex.match?(~r/\A[0-9a-f]{40}\z/, revision)
      {:ok, timestamp, 0} = DateTime.from_iso8601(commit["committer"]["date"])

      %{
        revision: revision,
        message: commit["message"] |> String.split("\n", parts: 2) |> hd() |> String.trim(),
        published_at: DateTime.truncate(timestamp, :second)
      }
    end)
  end

  def get!(url, opts \\ []) do
    case Req.get!(
           url,
           [decode_body: false, redirect: false, receive_timeout: 90_000, headers: [{"user-agent", "YAP-game-data"}]] ++
             opts
         ) do
      %{status: 200, body: body} -> body
      %{status: code} -> raise "Game data import failed for #{url} (HTTP #{code})"
    end
  end

  # PoB uses both "1.0 Export" and "Export from 1.0.1" in its release
  # history. A two-part release is the .0 patch, never a later hotfix.
  def export_patch(message) do
    with true <- Regex.match?(~r/\bexport\b|\badd new .+ data\b/i, message),
         [[_, version]] <- Regex.scan(~r/(?<![\d.])(\d+\.\d+(?:\.\d+)?)(?!\d|\.\d)/, message) do
      case String.split(version, ".") do
        [_, _] -> version <> ".0"
        [_, _, _] -> version
      end
    else
      _ -> nil
    end
  end

  def manifest!(source, revision) do
    true = valid_sha?(revision)
    url = "https://api.github.com/repos/#{repository(source)}/git/trees/#{revision}?recursive=1"
    %{"sha" => ^revision, "truncated" => false, "tree" => files} = url |> get!() |> JSON.decode!()

    blobs =
      for %{"type" => "blob", "path" => path, "sha" => sha} <- files, into: %{} do
        true = valid_sha?(sha)
        {path, sha}
      end

    %{repository: repository(source), revision: revision, blobs: blobs}
  end

  def read!(%{repository: repo, revision: revision, blobs: blobs}, path) do
    expected = Map.fetch!(blobs, path)
    body = get!("https://raw.githubusercontent.com/#{repo}/#{revision}/#{path}")

    if blob_id(body) != expected, do: raise("File does not match the pinned export: #{path}")
    body
  end

  def valid_sha?(sha), do: is_binary(sha) and Regex.match?(~r/\A[0-9a-f]{40}\z/, sha)

  def blob_id(bytes) do
    :crypto.hash(:sha, ["blob ", to_string(byte_size(bytes)), 0, bytes]) |> Base.encode16(case: :lower)
  end
end
