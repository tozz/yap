defmodule Yap.Calculations.Chains.Orbit do
  @moduledoc """
  Evidence for feeding the Herald with extracted blades. Extraction and
  orbiting blades are different stat tables. A projectile count alone
  never establishes that an Impale or a subsequent blade hit connected.
  """
  alias Yap.Calculations.Chains
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Interactions.{Context, Timing}
  alias Yap.Calculations.Synergies.{Hit, Sequence}

  @whirl "SkillGemWhirlingBlades"
  @blade "SkillGemBladeVortex"
  @blocked ~w(cannot_inflict_decay supported_skill_is_triggered base_deal_no_damage)
  def producer, do: @whirl
  def consumer, do: @blade

  def producer?(key), do: key in [@whirl, "SkillGemEtherealKnives"]

  # Planning only needs to establish that one hit can supply an Impale.
  # Combat's Whirling Blades timing model below remains specific to that skill.
  def supply(ctx) do
    with %{key: @blade} = blade <- ctx.skills["BladeVortexPlayer"],
         :ok <- extraction(ctx, blade),
         :ok <- Validation.skill(ctx, blade),
         true <- usable?(blade),
         1 <- Context.value(blade.main, "blade_vortex_number_of_extractions_per_use_time") do
      case Enum.find(Context.ordered_skills(ctx), &supplies?(ctx, &1)) do
        nil -> {:review, "Check which attack supplies Impales for Blade Vortex on this set."}
        source -> {:ok, source.name}
      end
    else
      {status, _} = result when status in [:error, :review] -> result
      _ -> {:review, "Check the Blade Vortex effect on this export."}
    end
  end

  defp supplies?(ctx, skill) do
    input = ctx.input

    producer?(skill.key) and Validation.skill(ctx, skill) == :ok and is_nil(Validation.hit_blocker(ctx, skill)) and
      usable?(skill) and skill.checked.stats["cannot_impale"] != 1 and
      Context.value(skill.main, "inflict_impale_X_times_on_hit") == 1 and
      Hit.physical_attack?(put_in(input.equipment.items, ctx.items), skill.main, skill.checked.stats, ctx.totals)
  end

  def check(ctx) do
    with %{} = whirl <- ctx.skills["WhirlingBladesPlayer"],
         %{} = blade <- ctx.skills["BladeVortexPlayer"],
         true <- whirl.key == @whirl and blade.key == @blade,
         :ok <- Validation.skill(ctx, blade),
         :ok <- extraction(ctx, blade),
         true <- supplies?(ctx, whirl) and usable?(blade),
         true <- "Channel" in blade.main["active_skill"]["types"],
         true <- "Dagger" in blade.main["active_skill"]["weapon_restrictions"],
         1 <- Context.value(blade.main, "blade_vortex_number_of_extractions_per_use_time"),
         1 <- Context.value(blade.main, "cannot_impale"),
         %{} = storm <- Chains.part(blade.main, "BladeVortexStormPlayer"),
         1 <- Context.value(storm, "cannot_extract_impale"),
         50 <- Context.value(storm, "blade_vortex_number_of_segments"),
         540 <- Context.value(storm, "blade_vortex_blade_rotation_degrees_per_second"),
         hits when is_integer(hits) and hits > 0 <-
           Context.value(storm, "blade_vortex_maximum_number_of_hits_per_blade", blade.rank) do
      durability = hits + Map.get(blade.checked.stats, "support_number_of_additional_uses_before_expiry", 0)

      {:ok,
       %{max_hits: durability, max_blades: 50, degrees: 540, rank: blade.rank, cooldown: Timing.recharge(ctx, blade)}}
    else
      {:error, _} = error -> error
      {:review, reason} -> {:error, reason}
      _ -> {:error, "Check that Whirling Blades can Impale and Blade Vortex can extract it on this set."}
    end
  end

  defp extraction(ctx, blade) do
    stats = blade.checked.stats
    extra = "extract_up_to_X_additional_impale_stacks_on_hit"
    chance = "surpassing_chance_%_to_extract_up_to_an_additional_impale_stack"
    implicit = Enum.any?(ctx.items, fn {_, item} -> "DaggerImplicitExtractAdditionalImpale1" in item.implicits end)

    cond do
      Map.get(stats, "inflict_impale_X_times_on_hit", 0) > 0 ->
        {:error, "Blade Vortex cannot extract Impales with Impale support."}

      stats["cannot_extract_impale"] == 1 or Context.constant?(blade.main, "cannot_extract_impale", 1) ->
        {:error, "This link prevents Blade Vortex from extracting Impales."}

      Map.get(stats, extra, 0) > 0 or Context.stat(ctx, extra) > 0 or Context.stat(ctx, chance) > 0 or implicit ->
        {:review,
         "Extra Impale extraction changes how many hits Blade Vortex can supply. Check the linked skill, dagger and passives."}

      true ->
        :ok
    end
  end

  defp usable?(row) do
    active = row.main["active_skill"]

    active["is_manually_casted"] == true and "Attack" in active["types"] and "Hit" in active["types"] and
      not Enum.any?(@blocked, &(row.checked.stats[&1] == 1 or Context.constant?(row.main, &1, 1)))
  end

  def steps([herald, whirl, wrath]) do
    extract =
      Sequence.step(
        "Blade Vortex",
        :blades,
        "Channel to extract Impales on that enemy. Orbiting blades can keep hitting after you stop.",
        spends: [:impale]
      )

    [
      herald,
      %{
        whirl
        | instruction: "Impale a living enemy with the knives. Count only hits that connect.",
          gives: [:impale, :decay]
      },
      extract,
      wrath
    ]
  end
end
