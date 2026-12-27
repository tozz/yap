# mix run --no-start scripts/skill_links.exs [SkillGemTwister]
# Read bundled gem data only. This measures socket compatibility, not damage.
defmodule SkillLinks do
  alias Yap.Builds.Skills

  def survey(path, focus) do
    %{"patch" => patch, "revision" => revision, "gems" => gems} =
      path |> File.read!() |> :zlib.gunzip() |> JSON.decode!()

    supports = for {id, %{"kind" => "support"}} <- gems, do: id
    rows = for {id, %{"kind" => kind}} <- gems, kind in ~w(skill spirit), do: id

    singles =
      Map.new(rows, fn id ->
        accepted = Enum.filter(supports, &fits?(gems, id, [&1]))
        {id, MapSet.new(accepted)}
      end)

    counts = singles |> Map.values() |> Enum.map(&MapSet.size/1) |> Enum.sort()
    suggestions = for id <- rows, key <- gems[id]["recommended"] || [], do: {id, key}
    rejected = Enum.count(suggestions, fn {id, key} -> key not in singles[id] end)

    IO.puts("\nGem patch #{patch} (#{revision})")
    IO.puts("#{length(rows)} skills and Spirit gems × #{length(supports)} supports")
    IO.puts("#{Enum.sum(counts)} accepted single links, median #{Enum.at(counts, div(length(rows), 2))} per row")
    IO.puts("#{rejected} of #{length(suggestions)} catalogue recommendations rejected as a single link")

    if Map.has_key?(singles, focus) do
      pairs(gems, focus, singles[focus], supports)
    else
      IO.puts("#{focus} missing from this catalogue")
    end
  end

  defp pairs(gems, focus, singles, supports) do
    # Test the entire row, including supports that cannot link in isolation.
    {total, enabled} =
      for a <- supports, b <- supports, a < b, fits?(gems, focus, [a, b]), reduce: {0, 0} do
        {count, extra} ->
          if a in singles and b in singles do
            {count + 1, extra}
          else
            {count + 1, extra + 1}
          end
      end

    count = MapSet.size(singles)
    rejected = div(count * (count - 1), 2) - (total - enabled)

    IO.puts("#{gems[focus]["name"]} accepts #{count} singles and #{total} unordered pairs")
    IO.puts("#{enabled} accepted pairs include a support that fails on its own")
    IO.puts("#{rejected} pairs of individually accepted supports fail together")
  end

  defp fits?(gems, id, links) do
    # All sets, no allocated nodes. No tree-specific unlocks participate.
    row = %{"id" => id, "set" => "all", "supports" => links}
    Skills.valid?(%{choices: %{}}, gems, %{"allocated" => %{}, "skills" => [row]})
  end
end

focus = List.first(System.argv(), "SkillGemTwister")

for path <- Path.wildcard("priv/gems/*.json.gz"), not String.ends_with?(path, "-scaling.json.gz") do
  SkillLinks.survey(path, focus)
end
