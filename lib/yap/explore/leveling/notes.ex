defmodule Yap.Explore.Leveling.Notes do
  @moduledoc false
  alias Yap.Builds.Allocation
  alias Yap.Calculations.Progression
  alias Yap.Calculations.Synergies.Links
  alias Yap.Explore.Leveling.Path
  alias Yap.Explore.SkillConditions

  def warnings(ctx, original) do
    goal = ctx.goal
    limited = Path.limited(ctx.tree, %{level: goal.level, campaign: goal.campaign, asc: goal.ascendancy_points})
    rows = ctx.target["skills"] || []

    for {true, warning} <- [
          {original != ctx.target, "The destination includes excluded gear. The suggested stages skip it."},
          {not Allocation.valid?(limited, ctx.character, original),
           "The destination exceeds the current Explore allowances. The earlier stages still use those limits."},
          {rows == [] and ctx.dreamer, "No skills are saved here. The dagger skills below are suggestions."},
          {rows == [] and not ctx.dreamer,
           "This destination has no socketed skills. Choose a main skill to plan its links and weapons."},
          {Progression.check(rows, ctx.gems, goal.level) != :ok, "Some destination skills need a higher level."}
        ],
        do: warning
  end

  def write(ctx, point, kit) do
    rows = kit.snapshot["skills"] || []
    active = Enum.map(rows, & &1["id"])
    destination = ctx.target["skills"] || []
    next = Enum.find(destination, &(&1["id"] not in active and Progression.required(ctx.gems[&1["id"]]) > point.level))

    items =
      for {_, %{"item" => "unique:" <> _ = id}} <- Enum.sort(ctx.target["gear"] || %{}),
          item = ctx.picker.items[id],
          do: item.summary.name

    text =
      [
        "Around level #{point.level} · #{point.campaign} campaign points · #{point.asc} Ascendancy points.",
        play(ctx, kit, active),
        handoff(Map.get(ctx, :placement, false), kit),
        SkillConditions.ritual(kit.snapshot),
        weapons(ctx, kit),
        switch(ctx, next),
        reserve(kit.sets),
        acquire(Enum.uniq(items), active, kit.companions > 0 and ctx.companions >= 3)
      ] ++ kit.cautions

    text
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.join("\n\n")
    |> String.slice(0, 1000)
  end

  defp handoff(true, kit) do
    if Enum.any?(kit.sets, &(&1.id == "2")) do
      "Use Set II for damage. Place Blazing Vortex on Set I once you can equip its bow."
    end
  end

  defp handoff(false, _), do: nil

  defp weapons(ctx, kit) do
    for grant <- ctx.grants, kit.snapshot["allocated"][grant.key] do
      case Enum.find(kit.sets, &(grant.effect in &1.grants)) do
        nil -> "Check the weapon requirement for #{grant.name} before using it."
        set -> "#{grant.name} works with the suggested weapon on Set #{numeral(set.id)}."
      end
    end
    |> Enum.join(" ")
    |> case do
      "" -> nil
      line -> line
    end
  end

  defp numeral(set), do: %{"1" => "I", "2" => "II", "3" => "III"}[set]

  defp play(_, _, []), do: "Follow the passive path. Check your main skill and weapon before moving on."

  defp play(ctx, kit, [first | _] = ids) do
    cond do
      "SkillGemViperStrike" in ids and Enum.any?(kit.sets, & &1.lethal) ->
        "Open with Viper Strike. Lethal Venom prevents another ordinary poison until the first expires."

      "SkillGemViperStrike" in ids ->
        "Use Viper Strike with a physical dagger. Reapply poison as it expires and keep moving between attacks."

      kit.companions > 0 ->
        set = Enum.max_by(kit.sets, &length(&1.cost.companions))

        attack =
          kit.snapshot["skills"]
          |> Links.active(set.id)
          |> Enum.find_value(fn row ->
            gem = ctx.gems[row["id"]]

            if "Attack" in gem["tags"] and "Companion" not in gem["tags"] and is_nil(SkillConditions.condition(gem)),
              do: gem["name"]
          end)

        lead =
          if kit.companions == 1 do
            "Start with one companion."
          else
            "Use Trusted Kinship to keep two companion types active if your Spirit allows it."
          end

        if attack, do: lead <> " Attack alongside them with #{attack}.", else: lead

      set = Enum.find(kit.sets, & &1.orbit) ->
        play = "Use #{set.impale} to Impale a living enemy, then channel Blade Vortex to extract Impales."

        if set.decay do
          "Activate Herald of Chayula. " <> play <> " Let the blades build Decay before using Dreamer’s Wrath."
        else
          play
        end

      Enum.any?(kit.sets, & &1.decay) ->
        "Activate Herald of Chayula. Build Decay with repeated attack hits, then use Dreamer’s Wrath on a living target."

      set = Enum.find(kit.sets, & &1.strike) ->
        "Build Combo with #{set.strike} before using #{Enum.join(set.combo, " or ")}."

      play = twister(ctx.gems, kit) ->
        play

      "SkillGemLightningArrow" in ids ->
        "Clear groups with Lightning Arrow. Keep a bow with useful hit damage while you level."

      "SkillGemIceShot" in ids ->
        "Use Ice Shot against groups. Keep the bow until you can equip and test your target weapon."

      true ->
        "Start with #{ctx.gems[first]["name"]}. Add the listed supports as you find them and open sockets."
    end
  end

  defp twister(gems, kit) do
    Enum.find_value(kit.sets, fn set ->
      rows = Links.active(kit.snapshot["skills"], set.id)
      twister = Enum.find(rows, &(&1["id"] == "SkillGemTwister"))
      source = Enum.find(rows, &(&1["id"] in ~w(SkillGemWhirlingSlash SkillGemWhirlwindLance)))

      if twister do
        setup = if source, do: "Use #{gems[source["id"]]["name"]} to create a Whirlwind, then fire Twister through it."

        if SkillConditions.parry?([twister]) do
          support = gems["SupportGemRetort"]["name"]
          Enum.join(List.wrap(setup) ++ ["Parry before Twister hits to gain a Frenzy Charge with #{support}."], " ")
        else
          setup
        end
      end
    end)
  end

  defp switch(_, nil), do: nil

  defp switch(ctx, row) do
    gem = ctx.gems[row["id"]]
    if level = Progression.required(gem), do: "Look for #{gem["name"]} from level #{level}."
  end

  defp reserve(sets) do
    for %{id: set, cost: cost} <- sets, cost.base > 0 or cost.unknown != [] or cost.life != [] do
      variable = if cost.unknown != [], do: " plus variable costs", else: ""
      life = if cost.life != [], do: " Check life reservation too.", else: ""

      label = numeral(set)

      "Set #{label} uses #{cost.base} base Spirit#{variable}. Check your reservation efficiency and available Spirit.#{life}"
    end
    |> Enum.join("\n")
    |> case do
      "" -> nil
      text -> text
    end
  end

  defp acquire([], _, _), do: nil

  defp acquire(names, skills, needs_third?) do
    cond do
      "Plaguefinger" in names and "SkillGemViperStrike" in skills ->
        "Save a dagger with elemental damage for Plaguefinger. Compare the pair before switching."

      needs_third? and "Sylvan's Effigy" in names ->
        "Wait for Sylvan’s Effigy and enough Spirit before adding a third companion type."

      true ->
        "Look for #{Enum.join(Enum.take(names, 3), ", ")}. Check the requirements before swapping."
    end
  end
end
