defmodule Yap.Calculations.Loadout do
  @moduledoc """
  What a single set can supply while equipped. Keep separate the
  availability of an action, its resource cost and persistence on swap.
  """
  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Chains, Grants, Mechanics}
  alias Yap.Calculations.Chains.{Mirage, Validation}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Synergies.{Evidence, Links}

  def summarize(ctx, tree, state, job) do
    set = ctx.input.weapon_set
    branch = state["sets"][set] || %{}
    skills = skills(ctx)
    sources = grants(ctx)
    usable = for skill <- skills, is_nil(skill.reason), into: %{}, do: {skill.key, skill.name}
    permissions = permissions(ctx, tree, usable)
    limits = Mechanics.companion_limit(ctx.report)
    active = chains(ctx, usable)

    blocked_dodge =
      Map.has_key?(ctx.sources, "VoidIllusionPlayer") and
        Enum.any?(ctx.skills, fn {_, row} ->
          Map.has_key?(usable, row.key) and "DodgeReplacement" in (row.main["active_skill"]["types"] || [])
        end)

    granted =
      for grant <- sources,
          not (blocked_dodge and grant.id == "VoidIllusionPlayer"),
          grant.id != "MetaMirageDeadeyePlayer" or not is_nil(Mirage.trigger(ctx)),
          into: %{},
          do: {"grant:" <> grant.id, grant.name}

    capabilities =
      Map.new(usable, fn {key, name} -> {"skill:" <> key, name} end)
      |> Map.merge(granted)
      |> Map.merge(permissions)
      |> Map.merge(Map.new(active, &{Atom.to_string(&1.kind), payoff(&1.kind)}))

    hands =
      for slot <- ["main" <> set, "off" <> set],
          item = ctx.input.equipment.items[slot] do
        %{slot: slot, name: item.name, label: get_in(ctx, [:labels, slot]), active: is_map_key(ctx.items, slot)}
      end

    passives =
      for {key, value} <- Enum.sort(branch) do
        entry = ctx.input.passives[key]

        name =
          if entry.choice,
            do: "#{entry.name} · #{entry.choice[:name] || String.upcase(entry.choice.id)}",
            else: entry.name

        %{key: key, name: name, value: value}
      end

    %{
      id: set,
      job: job,
      hands: hands,
      skills: skills,
      grants: sources,
      permissions: permissions,
      capabilities: capabilities,
      chains: active,
      passives: passives,
      points: Allocation.set_cost(tree, branch),
      cost: ctx.cost,
      spirit: ctx.report.metrics[:spirit][:value],
      limits: limits,
      issues: issues(ctx, skills),
      notes: conditions(ctx, job, active, blocked_dodge),
      attributes: ctx.attributes,
      squire: ctx.squire
    }
  end

  def payoff(:decay), do: "Build and consume Decay"
  def payoff(:vortex), do: "Blazing Vortex copies"
  def payoff(:thunder), do: "Spend a Power Charge"

  defp chains(ctx, usable) do
    for kind <- [:decay, :vortex],
        {:ok, _} <- [Validation.source(kind, ctx)],
        key <- Enum.sort(Map.keys(usable)),
        {:ok, path} <- [Validation.check(kind, ctx, ctx, key)],
        do: Map.drop(path, [:proof])
  end

  defp permissions(ctx, tree, usable) do
    companion = Mechanics.companion_limit(ctx.report)
    catalogue = Mechanics.Sources.load(tree, ctx.input)

    {rows, checked} =
      Enum.zip(ctx.input.skills, ctx.report.skills)
      |> Enum.filter(fn {row, _} -> Map.has_key?(usable, Path.basename(row.id)) end)
      |> Enum.unzip()

    input = %{ctx.input | skills: rows}
    report = %{ctx.report | skills: checked}
    stack = Mechanics.evaluate(:stack, catalogue, input, report)
    necrotic = Mechanics.evaluate(:necrotic, catalogue, input, report)

    label =
      case stack.active do
        [:viper] -> "Multiple poisons · Viper Strike’s initial hit with two daggers"
        [:escalating] -> "Multiple poisons · supported hits only"
        _ -> "Multiple ordinary poisons"
      end

    for {key, label, true} <- [
          {"two", "Two companion types", companion in [:two, :distinct]},
          {"three", "Three companion types", companion == :distinct},
          {"plaguefinger", "All hit damage for poison",
           Context.has?(ctx, :all_hit_damage) and ctx.report.poison.status == :available},
          {"stack", label, Mechanics.permits?(stack)},
          {"necrotic", "Conditional Necrotic Poison", Mechanics.permits?(necrotic)}
        ],
        into: %{},
        do: {key, label}
  end

  defp skills(ctx) do
    for row <- Links.active(ctx.rows, ctx.input.weapon_set) do
      key = row["id"]
      gem = ctx.gems[key]

      reason =
        case Enum.find_value(ctx.skills, fn {_, active} -> if active.key == key, do: active end) do
          nil ->
            "Missing effect data."

          active ->
            case Validation.skill(ctx, active) do
              :ok -> nil
              {:error, message} -> message
            end
        end

      %{
        key: key,
        name: gem["name"],
        reason: reason,
        reserve_all: Enum.any?(gem["parts"], &("ReserveInAllSets" in &1["types"])),
        links: for(support <- row["supports"], do: ctx.gems[support]["name"])
      }
    end
  end

  defp grants(ctx) do
    passive =
      for {_, entry} <- ctx.input.passives,
          %{source: %{"granted_skill" => id}} = node <- [entry, entry.choice],
          is_binary(id),
          do: {id, node[:name] || entry.name}

    equipped =
      for {_, %{reviewed: true, unique: true} = item} <- ctx.items, id <- item.grants, do: {id, item.name}

    grants =
      for {id, provider} <- Enum.sort(passive ++ equipped),
          [primary | _] <- [ctx.input.scaling[id]["effects"]],
          not (is_map_key(ctx.report.blockers, :reservation) and Grants.reserves_spirit?(primary)),
          effect <- ctx.input.scaling[id]["effects"] || [],
          %{"active_skill" => %{"display_name" => name}} <- [effect],
          is_map_key(ctx.sources, effect["id"]),
          is_binary(name) and name != "",
          do: %{
            name: grant_name(name, primary, provider),
            id: effect["id"],
            provider: provider,
            description: Yap.GameData.plain(effect["active_skill"]["description"] || "")
          }

    Enum.uniq_by(grants, &{&1.name, &1.provider})
  end

  defp grant_name("Command: {0}" <> _, %{"active_skill" => %{"display_name" => "Command: {0}" <> _}}, provider),
    do: provider

  defp grant_name("Command: {0}" <> _, %{"active_skill" => %{"display_name" => primary}}, _)
       when is_binary(primary) and primary != "" do
    "Command: " <> primary
  end

  defp grant_name(name, _, provider), do: Grants.display_name(name, provider)

  @doc "Confirmed equipment failures, including hand conflicts, without provisional requirements."
  def equipment_blockers(ctx) do
    for {slot, reasons} <- Enum.sort(ctx.report.blocked),
        reason <- reasons,
        do: "#{ctx.input.equipment.items[slot].name} · #{reason}"
  end

  defp issues(ctx, skills) do
    # A provisional item stays out of verified calculations. A transition
    # can ask for confirmation without claiming its requirements failed.
    provisional =
      for {slot, item} <- Enum.sort(ctx.input.equipment.items),
          not is_map_key(ctx.items, slot) and not is_map_key(ctx.report.blocked, slot),
          do: "#{item.name} · Equipment requirements are unverified."

    socket = for %{name: name, reason: reason} <- skills, reason, do: "#{name} · #{reason}"

    conditions =
      for {true, text} <- [
            {not Mechanics.companions_allowed?(ctx.report, ctx.cost.companions),
             "This set needs permission for #{length(ctx.cost.companions)} different companion types."},
            {(ctx.cost.base > 0 or ctx.cost.unknown != []) and not is_nil(ctx.report.blockers[:reservation]),
             "This set needs Spirit but cannot reserve it."}
          ],
          do: text

    Enum.uniq(List.wrap(ctx.report.hand_conflict) ++ equipment_blockers(ctx) ++ provisional ++ socket ++ conditions)
  end

  defp conditions(ctx, job, active, blocked_dodge) do
    spread = ctx.skills["HeraldOfPlaguePlayer"]
    herald = Chains.identify(ctx.input)
    bow = Enum.any?(ctx.items, fn {_, item} -> Chains.provider(:vortex) in item.grants end)

    source =
      for {kind, true} <- [decay: herald, vortex: bow],
          not Enum.any?(active, &(&1.kind == kind)) do
        case Validation.source(kind, ctx) do
          {:error, text} -> text
          {:ok, _} -> "Add a compatible attack for #{payoff(kind)}."
        end
      end

    other =
      for {flag, text} <- [
            {ctx.report.poison.repeat_blocked,
             "Lethal Venom blocks repeated ordinary poisons. Switching weapons cannot remove a shared passive."},
            {Context.has?(ctx, :unique_beast), "The Natural Order still limits you to one unique tamed beast."},
            {ctx.skills["RhoaMountPlayer"], "The Rhoa can fight unmounted. Riding requires a bow or spear."},
            {blocked_dodge, "Void Illusion needs a dodge roll. A skill on this set replaces it."},
            {Context.has?(ctx, :only_fire),
             "Only fire damage can be dealt. Check conversion before counting an elemental hit."},
            {Context.has?(ctx, :no_elemental_ailments), "Elemental ailments are disabled."},
            {ctx.cost.unknown != [], "Variable Spirit · #{Enum.join(ctx.cost.unknown, ", ")}"},
            {ctx.cost.life != [], "Reserves Life · #{Enum.join(ctx.cost.life, ", ")}"},
            {ctx.report.goal_warnings[:reservation], "Unverified equipment may remove Spirit."},
            {ctx.sources["SquireCompanionPlayer"],
             "A Squire uses its own weapon and sockets. Player hits do not count as Squire attacks."}
          ],
          flag,
          do: text

    mirage =
      if ctx.sources["MetaMirageDeadeyePlayer"] do
        case Mirage.target(ctx) do
          nil -> ["Mirage Deadeye needs a trigger and its own socketed projectile attack."]
          target -> [Mirage.instruction(target)]
        end
      else
        []
      end

    source ++ other ++ spread_notes(ctx, spread, job) ++ mirage
  end

  defp spread_notes(_, nil, _), do: []

  defp spread_notes(ctx, row, job) do
    if Evidence.matches?(row.key, ctx.gems[row.key], ctx.input.scaling) do
      text =
        if job == "boss" do
          "Herald of Plague has no spread target on a boss without adds."
        else
          "Herald of Plague needs a poisoned kill near other enemies."
        end

      [
        text
        | for(
            "SupportGemDeadlyHeralds" <- row.checked.links,
            do: "Deadly Heralds adds a cost but cannot scale a separate Herald hit."
          )
      ]
    else
      []
    end
  end

  def transitions(sets) do
    for from <- sets, to <- sets, from.id != to.id, do: delta(from, to)
  end

  def delta(from, to) do
    %{
      from: from.id,
      to: to.id,
      lost: difference(from, to),
      gained: difference(to, from),
      notes: to.notes -- from.notes,
      reservation: to.cost.base - from.cost.base,
      spirit: (to.spirit || 0) - (from.spirit || 0)
    }
  end

  defp difference(from, to) do
    capability =
      for {key, label} <- from.capabilities,
          not Map.has_key?(to.capabilities, key),
          not String.starts_with?(key, "grant:"),
          do: label

    grants =
      for grant <- from.grants,
          key = "grant:" <> grant.id,
          Map.has_key?(from.capabilities, key),
          grant not in to.grants or not Map.has_key?(to.capabilities, key),
          do: if(grant.name == grant.provider, do: grant.name, else: "#{grant.name} from #{grant.provider}")

    Enum.sort(Enum.uniq(capability ++ grants))
  end
end
