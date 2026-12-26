defmodule Yap.Builds.Plan do
  @moduledoc """
  Validates the current tree and each milestone independently of the browser pathfinder.
  Starts are implicit. Each selected key holds true, a travel effect or
  the chosen effect ID. Weapon sets contain only their own allocations.
  """

  alias Yap.Builds.{Allocation, Gear, Skills}

  @allocation ~w(ascendancy allocated sets skills gear)
  @keys ~w(class name notes milestones gem_revision gear_revision gear_baseline) ++ @allocation
  @milestone_keys ~w(title notes) ++ @allocation
  @max_milestones 100

  def max_milestones, do: @max_milestones

  def new(tree, class_name, example?) do
    %{
      "id" => Ecto.UUID.generate(),
      "sequence" => 0,
      "revision" => tree.revision,
      "version" => tree.version,
      "name" => if(example?, do: "Arc Stormweaver", else: "#{class_name} build"),
      "class" => class_name,
      "ascendancy" => if(example?, do: "Sorceress1", else: nil),
      "allocated" => %{},
      "example" => example?
    }
  end

  def validate(tree, %{"class" => class, "name" => name} = plan) do
    with true <- valid_name?(name),
         true <- valid_notes?(plan, 8_000),
         {:ok, character} <- Map.fetch(tree.classes, class),
         true <- Allocation.valid?(tree, character, plan),
         {:ok, gems} <- Skills.catalogue(tree, plan),
         true <- Skills.valid?(tree, gems, plan),
         {:ok, gear} <- Gear.catalogue(tree, plan),
         true <- Gear.valid?(tree, gear, plan),
         true <- milestones?(tree, character, plan, gems, gear) do
      {:ok, Map.take(plan, @keys)}
    else
      _ -> {:error, :invalid}
    end
  end

  def validate(_, _), do: {:error, :invalid}

  def without_notes(%{"milestones" => entries} = plan) do
    plan
    |> Map.delete("notes")
    |> Map.put("milestones", Enum.map(entries, &Map.delete(&1, "notes")))
  end

  def without_notes(plan), do: Map.delete(plan, "notes")

  # Match textarea maxlength, which counts UTF-16 code units.
  defp valid_notes?(%{"notes" => text}, limit) do
    is_binary(text) and byte_size(text) <= 3 * limit and String.valid?(text) and
      not String.contains?(text, <<0>>) and
      byte_size(:unicode.characters_to_binary(text, :utf8, :utf16)) <= 2 * limit
  end

  defp valid_notes?(_, _), do: true

  # Captures inherit the class and tree pin. Their order is the author's,
  # including after a respec, and titles need not be unique.
  defp milestones?(tree, character, plan, gems, gear) do
    milestones = Map.get(plan, "milestones", [])

    is_list(milestones) and length(milestones) <= @max_milestones and
      valid_baseline?(plan, length(milestones)) and
      Enum.all?(milestones, fn
        %{"title" => title} = entry ->
          valid_name?(title) and valid_notes?(entry, 2_000) and
            Enum.all?(Map.keys(entry), &(&1 in @milestone_keys)) and
            Allocation.valid?(tree, character, entry) and Skills.valid?(tree, gems, entry) and
            Gear.valid?(tree, gear, entry)

        _ ->
          false
      end)
  end

  # A restored stage can move to the last position and back. Zero means
  # the first milestone was removed, leaving no earlier comparison.
  defp valid_baseline?(%{"gear_baseline" => n}, count), do: count > 0 and is_integer(n) and n >= 0 and n <= count

  defp valid_baseline?(_, _), do: true

  # Count Unicode code points like the editor. PostgreSQL jsonb rejects NUL.
  def valid_name?(name) when is_binary(name) and byte_size(name) in 1..256 do
    String.valid?(name) and not String.contains?(name, <<0>>) and
      Regex.match?(~r/[^\p{White_Space}\x{FEFF}\x{180E}]/u, name) and length(String.codepoints(name)) <= 60
  end

  def valid_name?(_), do: false
end
