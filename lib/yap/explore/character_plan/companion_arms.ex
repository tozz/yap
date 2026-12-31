defmodule Yap.Explore.CharacterPlan.CompanionArms do
  @moduledoc """
  Join a companion permission, an Ascendancy benefit and a main hand.
  A two-handed weapon can introduce another dependency. Compare each
  provider of that permission against a weapon needing no extra slot.
  Only an equipped, independently verified final set earns the transfer.
  """
  alias Yap.Calculations.{CompanionDamage, Equipment, Priorities, Requirements}
  alias Yap.Calculations.Mechanics.{Index, Release}
  alias Yap.Explore.CharacterPlan.{Candidates, Granted, Style}

  @oversized ["Two Hand Mace", "Two Hand Sword", "Two Hand Axe"]

  def expand(%{draft: d} = ctx, candidates) do
    seeds =
      for %{mechanic: key} = dir <- candidates,
          key in [:two, :three] and not is_map_key(dir, :swap) and not is_map_key(dir, :partners),
          do: dir

    # The reviewed transfer sits behind Wild Protector, four points from the start.
    if seeds != [] and d.ascendancy_points >= 4 do
      index = Map.get_lazy(ctx, :index, fn -> Index.load(ctx) end)
      arms = Enum.flat_map(Index.recommendations(index, :companion_weapon_damage), &trials(ctx, index, &1, seeds))

      Enum.uniq(arms ++ candidates)
    else
      candidates
    end
  end

  defp trials(ctx, index, %{source: {:ascendancy, key}, modifies: %{companion_weapon_damage: percent}}, seeds) do
    branch = ctx.tree.nodes[key]["ascendancyId"]
    abilities = Style.index(ctx)
    granted = length(Granted.companions(ctx))

    seeds =
      for dir <- seeds,
          dir.branch == branch and ready?(ctx, dir),
          Enum.all?(dir.skills, &(is_map_key(ctx.gems, &1) and is_map_key(abilities, &1))),
          granted + Enum.count(dir.skills, &("Companion" in ctx.gems[&1]["tags"])) >= required(dir.mechanic),
          do: dir

    if seeds == [] do
      []
    else
      access = Index.recommendations(index, :oversized_weapons)
      weapons = weapons(ctx, index, percent)
      actions = Candidates.companion_actions(ctx)

      for seed <- seeds,
          weapon <- weapons,
          permission <- permissions(ctx, seed, weapon, access),
          attack <- attacks(ctx, seed, weapon, actions, abilities),
          option = propose(ctx, seed, key, weapon, permission, attack),
          Style.matches?(ctx, option) and Style.possible?(ctx, option),
          uniq: true do
        option
      end
    end
  end

  defp trials(_, _, _, _), do: []

  defp required(:three), do: 3
  defp required(:two), do: 2

  defp ready?(ctx, %{item: role}) when not is_nil(role) do
    with %{key: key} <- ctx.sources.items[role] do
      eligible?(ctx, {:unique, key})
    else
      _ -> false
    end
  end

  defp ready?(_, _), do: true

  defp weapons(%{draft: draft} = ctx, index, percent) do
    selected = Style.types(draft.weapon)
    reviewed = for %{source: {:unique, id}} <- Index.recommendations(index, :main_hand_damage), do: id
    bases = for {key, base} <- ctx.gear["bases"], "weapon" in base["tags"], do: "base:" <> key
    owned = Map.get(ctx, :owned, %{})
    candidates = Enum.uniq(Map.keys(owned) ++ reviewed ++ bases)

    weapons =
      for id <- candidates,
          id not in draft.availability.excluded,
          entry = Equipment.catalogue_item(ctx.picker, id),
          "main1" in entry.slots and (selected == [] or entry.class in selected),
          {:ok, item} <- [Equipment.describe(ctx.gear, id)],
          item.weapon and Requirements.verifiable?(item) and item.requirements.level <= draft.level,
          available?(ctx, id, Map.has_key?(owned, id)),
          damage = estimate(ctx, id, item, owned[id], percent) do
        %{
          id: id,
          type: entry.class,
          flags: item.flags,
          name: item.name,
          average: damage.average,
          source: damage.source,
          physical: is_map_key(damage.added, "physical")
        }
      end

    # Compare all measured and reviewed weapons. For unmodified bases
    # keep the strongest of each compatible class and every required base.
    {plain, others} =
      Enum.split_with(weapons, &(&1.source == :plain and &1.id not in draft.availability.required))

    best = plain |> Enum.sort_by(&{-&1.average, &1.id}) |> Enum.uniq_by(& &1.type)
    Enum.sort_by(others ++ best, &{-&1.average, &1.id})
  end

  defp available?(ctx, "base:" <> key, owned) do
    base = ctx.gear["bases"][key]

    Release.weapon?(ctx.gear, key) and
      (owned or
         (base["drop_level"] <= ctx.draft.level and "runeforged" not in base["tags"] and
            not String.contains?(key, "Unique")))
  end

  defp available?(ctx, id, _), do: Release.weapon?(ctx.gear, id)

  defp estimate(ctx, id, _, nil, percent), do: CompanionDamage.project(ctx.gear, id, percent)

  defp estimate(_, id, item, copies, percent) do
    for {_, %{"damage" => ranges}} <- copies,
        added = CompanionDamage.displayed(Map.put(item, :id, id), ranges, percent) do
      added
    end
    |> Enum.max_by(& &1.average, fn -> nil end)
  end

  defp permissions(ctx, seed, %{type: type}, providers) when type in @oversized do
    extra =
      for fact <- providers,
          eligible?(ctx, fact.source),
          do: fact.source

    # A required glove already supplies the permission. With the passive
    # pinned the gloves may still waive Strength, but the unpaired variant
    # is the same tree as the one that explicitly buys the passive.
    required = for {:unique, id} = grant <- extra, id in ctx.draft.availability.required, do: grant
    pinned = for {:passive, key} = grant <- extra, is_map_key(ctx.draft.pins, key), do: grant

    cond do
      required != [] -> required
      seed.mechanic == :two and pinned == [] -> [nil | extra]
      true -> extra
    end
  end

  defp permissions(_, %{mechanic: :three}, %{type: type}, _)
       when type in ~w(Bow Crossbow Staff Warstaff Talisman TrapTool Claw), do: []

  defp permissions(_, _, _, _), do: [nil]

  defp eligible?(ctx, {:unique, id}) do
    with false <- id in ctx.draft.availability.excluded,
         {:ok, item} <- Equipment.describe(ctx.gear, id) do
      item.requirements.level <= ctx.draft.level
    else
      _ -> false
    end
  end

  defp eligible?(_, {:passive, _}), do: true
  defp eligible?(_, _), do: false

  # Preserve explicit player actions. Otherwise choose a compatible
  # attack from the same reviewed skill pool used by the main planner.
  defp attacks(ctx, dir, weapon, actions, abilities) do
    fits = fn key ->
      skill = abilities[key]
      weapon.type in skill.types and not (:no_projectile_attacks in weapon.flags and "Projectile" in skill.tags)
    end

    requested = Enum.filter(ctx.draft.skills, &(&1 in actions))
    existing = Enum.filter(dir.skills, &(&1 in actions))

    cond do
      requested != [] ->
        Enum.filter(requested, fits)

      Enum.any?(existing, fits) ->
        Enum.filter(existing, fits)

      true ->
        actions
        |> Enum.filter(fits)
        |> Enum.sort_by(&(weapon.physical and abilities[&1].utility == :armour_break), :desc)
        |> Enum.take(1)
    end
  end

  defp propose(ctx, dir, key, weapon, permission, attack) do
    companions = Enum.filter(dir.skills, &("Companion" in ctx.gems[&1]["tags"]))
    action = ctx.gems[attack]["name"]
    title = "#{hd(String.split(dir.title, " · "))} · #{weapon.name}"
    play = "Use #{action} alongside your companions. Check their actual Spirit costs before switching."
    arm = %{weapon: weapon.id, permission: permission, average: weapon.average, marked: marked?(ctx, dir)}

    %{dir | skills: [attack | companions], links: [], title: title, play: play}
    |> Map.merge(%{companion_attack: attack, armament: arm, enabler: key})
  end

  defp marked?(ctx, dir) do
    with %{key: key} <- ctx.sources.items[:effigy],
         true <- dir.item == :effigy or key in ctx.draft.availability.required,
         {:ok, item} <- Equipment.describe(ctx.gear, key) do
      List.keymember?(item.bonuses, :marked_companion_damage, 0)
    else
      _ -> false
    end
  end

  def ids(%{armament: %{weapon: weapon, permission: {:unique, key}}}), do: [weapon, key]
  def ids(%{armament: %{weapon: weapon}}), do: [weapon]
  def ids(_), do: []

  def pin(goal, %{armament: %{permission: {:passive, key}}}) do
    %{goal | pins: Map.put_new(goal.pins, key, true)}
  end

  def pin(goal, _), do: goal

  def verify(ctx, %{direction: %{armament: arm} = dir} = setup, first, equipment) do
    required = required(dir.mechanic)

    with true <- Enum.any?(first.branches, &(&1.key == dir.enabler and &1.verified)),
         true <- permitted?(arm.permission, first.input, first.report),
         %{id: id, companions: count} = gain when id == arm.weapon and count >= required <-
           contribution(ctx, setup, first, equipment) do
      {:ok, gain}
    else
      _ -> {:error, :source}
    end
  end

  # A manually requested companion and weapon can also end up with the
  # transfer. Explain that benefit without introducing a new requirement.
  def verify(_, %{direction: %{swap: _}}, _, _), do: {:ok, nil}

  def verify(ctx, setup, %{report: %{companion_damage: %{}}} = first, equipment) do
    index = Map.get_lazy(ctx, :index, fn -> Index.load(ctx) end)

    gain =
      for %{source: {:ascendancy, key}} <- Index.recommendations(index, :companion_weapon_damage),
          Enum.any?(first.branches, &(&1.key == key and &1.verified)),
          do: contribution(ctx, setup, first, equipment)

    {:ok, List.first(gain)}
  end

  def verify(_, _, _, _), do: {:ok, nil}

  defp contribution(ctx, setup, first, equipment) do
    %{input: input, report: report} = first

    with [_ | _] = companions <- first.reservation.companions,
         %{id: id, percent: percent} = transfer <- report.companion_damage,
         true <- equipment.ids["main1"] == id,
         %{average: n} = result when n > 0 <-
           if(equipment.copies["main1"], do: transfer, else: CompanionDamage.project(input.gear, id, percent)) do
      main = input.equipment.items["main1"]
      pool = Style.index(ctx)
      breaker = Enum.find(first.rows, &match?(%{utility: :armour_break}, pool[&1["id"]]))

      access =
        case report.totals do
          %{giants_blood: 1, ignore_main_strength: 1} -> :gloves
          %{giants_blood: 1} -> :passive
          _ -> :ordinary
        end

      stats = %{
        providers: transfer.providers,
        strength: Requirements.needed(main, :str, report.totals),
        life: report.ratings.life,
        attributes: report.attributes,
        benefit: Priorities.fitted(setup.goal, report),
        access: access,
        mark: mark(first, pool),
        break: if(breaker && is_map_key(result.added, "physical"), do: ctx.gems[breaker["id"]]["name"]),
        companions: length(companions)
      }

      Map.merge(result, stats)
    else
      _ -> nil
    end
  end

  defp mark(%{rows: rows, input: input, report: report}, pool) do
    with row when not is_nil(row) <- Enum.find(rows, &match?(%{utility: :mark}, pool[&1["id"]])),
         %{unknown_requirements: false, transformed: false} <- report.coverage.items["off1"],
         %{name: name, bonuses: bonuses} <- input.equipment.items["off1"],
         {_, _, lower..upper//1} <- List.keyfind(bonuses, :marked_companion_damage, 0) do
      amount = report.totals[:marked_companion_damage] || "#{lower}–#{upper}"
      %{source: name, amount: amount, skill: row["id"]}
    else
      _ -> nil
    end
  end

  def notes(nil), do: []

  def notes(transfer) do
    pairing =
      case transfer.access do
        :gloves ->
          "Treefingers grants Giant’s Blood so you can wield a two-handed mace, sword or axe in one hand. " <>
            "Martial weapon requirements triple. The gloves waive main-hand Strength. Strength grants half its usual Life."

        :passive ->
          "Giant’s Blood lets you keep the off hand. Martial weapon requirements triple and Strength grants half its usual Life."

        :ordinary ->
          nil
      end

    attack = if transfer.break, do: "Use #{transfer.break} to weaken enemy Armour for your companions’ physical hits."

    mark =
      if bonus = transfer.mark do
        "#{bonus.source} grants #{bonus.amount}% increased companion damage while your Mark is on the target. " <>
          "This conditional bonus is separate from the weapon ranges."
      end

    Enum.reject([CompanionDamage.statement(transfer), pairing, attack, mark], &is_nil/1)
  end

  defp permitted?(nil, _, _), do: true

  defp permitted?({:passive, key}, input, report) do
    report.totals[:giants_blood] == 1 and Map.has_key?(input.passives, key)
  end

  defp permitted?({:unique, key}, input, report) do
    report.totals[:giants_blood] == 1 and report.totals[:ignore_main_strength] == 1 and
      match?(%{id: ^key}, input.equipment.items["gloves"])
  end
end
