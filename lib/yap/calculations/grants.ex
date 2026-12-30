defmodule Yap.Calculations.Grants do
  @moduledoc """
  Active skills obtained from an Ascendancy. Resolve the real provider
  after class and branch overrides. A grant is a passive purchase, never
  an extra gem in the player's sockets.
  """
  alias Yap.Calculations.{Objective, Passives}
  alias Yap.Calculations.Mechanics.{Knowledge, Release}
  alias Yap.Gems.Scaling

  def options(%{tree: tree, gear: gear, draft: d}) do
    character = tree.classes[d.class]

    candidates =
      for branch <- character["ascendancies"],
          d.ascendancy in [nil, branch["id"]],
          {key, entry} <- providers(tree, gear, character, branch),
          is_binary(entry.source["granted_skill"]),
          do: {branch, key, entry.name, entry.source["granted_skill"]}

    scaling = Scaling.reviewed(d.gem_revision, Enum.uniq(Enum.map(candidates, &elem(&1, 3))))

    for {branch, key, provider, id} <- candidates,
        grant = Knowledge.grant(id, scaling[id]) do
      %{
        key: key,
        branch: branch["id"],
        ascendancy: branch["name"],
        provider: provider,
        name: display_name(grant.name, provider),
        label: tree_label(tree, character, branch, key),
        id: id,
        effect: grant.effect,
        weapons: grant.weapons,
        types: grant.types
      }
    end
    |> Enum.sort_by(&{&1.ascendancy, &1.name, &1.key})
  end

  defp tree_label(tree, character, branch, key) do
    node = branch["overrides"][key] || character["overrides"][key] || tree.nodes[key]

    Enum.find_value(node["stats"], fn
      "Grants Skill: <underline>{" <> label -> String.trim_trailing(label, "}")
      _ -> nil
    end)
  end

  # Some variants have a description in the tree and no independent
  # scaling record. They can pin their real parent, never a gem or a
  # calculated target. Into the Shadows already has a direct grant.
  def variants(%{tree: tree, draft: d, gear: gear}, direct) do
    character = tree.classes[d.class]
    providers = MapSet.new(direct, &{&1.branch, &1.key})

    for branch <- character["ascendancies"],
        d.ascendancy in [nil, branch["id"]],
        {key, choices} <- tree.choices["options"],
        pool = branch["base"] || branch["id"],
        tree.nodes[key]["ascendancyId"] == pool,
        not MapSet.member?(providers, {branch["id"], key}),
        Objective.available?(tree, key, pool, branch["id"]),
        node = branch["overrides"][key] || character["overrides"][key] || tree.nodes[key],
        Release.passive?(gear, key, node["skill"]),
        choice <- choices,
        available_choice?(choice, tree, branch, character, gear),
        {name, skill} <- choice["grants"] || %{} do
      %{
        key: key,
        branch: branch["id"],
        ascendancy: branch["name"],
        provider: node["name"],
        name: name,
        skill: skill,
        choice: choice["key"]
      }
    end
  end

  defp available_choice?(%{"child" => true, "key" => key}, tree, branch, character, gear) do
    node = branch["overrides"][key] || character["overrides"][key] || tree.nodes[key]
    not is_nil(node) and Release.passive?(gear, key, node["skill"])
  end

  defp available_choice?(_, _, _, _, _), do: true

  # Djinn commands share a format string in scaling. The resolved
  # passive supplies the individual name shown on the tree.
  def display_name("Command: {0}" <> _, provider), do: provider
  def display_name(name, _), do: name

  defp providers(tree, gear, character, branch) do
    pool = branch["base"] || branch["id"]

    nodes =
      for {key, node} <- tree.nodes,
          node["ascendancyId"] == pool and node["isNotable"] == true,
          Objective.available?(tree, key, pool, branch["id"]),
          into: %{},
          do: {key, true}

    {entries, _} = Passives.resolve(tree, gear, character, branch["id"], nodes)
    entries
  end

  def target(grant), do: "grant:#{grant.branch}:#{grant.key}"

  # Some persistent grants can reserve Spirit through their supports.
  # With no Spirit, every exported rank of the base skill must be free.
  def spirit(effect) do
    case Scaling.reservation(effect) do
      nil -> 0
      amount when is_integer(amount) -> amount
      _ -> :unknown
    end
  end

  def reserves_spirit?(effect), do: spirit(effect) != 0

  def companion?(%{effect: effect, types: types}) do
    "CreatesCompanion" in types and effect != "WildProtectorPlayer"
  end

  def effects(input) do
    for id <- input.granted_skills,
        [effect | _] <- [input.scaling[id]["effects"]],
        is_map(effect["active_skill"]),
        do: effect
  end

  def companions(input), do: companion_effects(effects(input))

  def companion_effects(effects) do
    for effect <- effects,
        companion?(%{effect: effect["id"], types: effect["active_skill"]["types"] || []}),
        uniq: true,
        do: effect["id"]
  end

  def active?(input, grant) do
    match?(%{source: %{"granted_skill" => id}} when id == grant.id, input.passives[grant.key]) and
      input.ascendancy == grant.branch and grant.id in input.granted_skills and
      match?(%{"effects" => [%{"id" => effect} | _]} when effect == grant.effect, input.scaling[grant.id])
  end
end
