defmodule Yap.Builds.Plan do
  @moduledoc """
  Validates the current tree and each milestone independently of the browser pathfinder.
  Starts are implicit. Each selected key holds true, a travel effect or
  the chosen effect ID. Weapon sets contain only their own allocations.
  """

  alias Yap.Builds.{Allocation, Skills}

  @allocation ~w(ascendancy allocated sets skills)
  @keys ~w(class name milestones gem_revision) ++ @allocation
  @milestone_keys ["title" | @allocation]
  @max_milestones 100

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
         {:ok, character} <- Map.fetch(tree.classes, class),
         true <- Allocation.valid?(tree, character, plan),
         {:ok, gems} <- Skills.catalogue(tree, plan),
         true <- Skills.valid?(tree, gems, plan),
         true <- milestones?(tree, character, plan, gems) do
      {:ok, Map.take(plan, @keys)}
    else
      _ -> {:error, :invalid}
    end
  end

  def validate(_, _), do: {:error, :invalid}

  # Captures inherit the class and tree pin. Their order is the author's,
  # including after a respec, and titles need not be unique.
  defp milestones?(tree, character, plan, gems) do
    milestones = Map.get(plan, "milestones", [])

    is_list(milestones) and length(milestones) <= @max_milestones and
      Enum.all?(milestones, fn
        %{"title" => title} = entry ->
          valid_name?(title) and Enum.all?(Map.keys(entry), &(&1 in @milestone_keys)) and
            Allocation.valid?(tree, character, entry) and Skills.valid?(tree, gems, entry)

        _ ->
          false
      end)
  end

  # Count Unicode code points like the editor. PostgreSQL jsonb rejects NUL.
  defp valid_name?(name) when is_binary(name) and byte_size(name) in 1..256 do
    String.valid?(name) and not String.contains?(name, <<0>>) and
      Regex.match?(~r/[^\p{White_Space}\x{FEFF}\x{180E}]/u, name) and length(String.codepoints(name)) <= 60
  end

  defp valid_name?(_), do: false
end
