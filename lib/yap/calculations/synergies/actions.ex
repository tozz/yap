defmodule Yap.Calculations.Synergies.Actions do
  @moduledoc """
  Turn a single requested outcome into menu steps. Each action supplies
  its own instructions. Dependencies and order come from the mechanical
  index. A menu entry is a candidate. The selected export must separately
  prove the steps and links before a character can use them.
  """
  alias Yap.Calculations.Mechanics.{Facts, Index}
  alias Yap.Calculations.Synergies.Sequence

  # Resolve the unambiguous actions once, not on every LiveView render.
  # A second producer calls for an explicit choice of how to play.
  index = Index.new(Facts.declarations())

  @steps (for event <- ~w(mark_activation extra_eruption ground_eruption remote_nova totem_projectile)a,
              into: %{} do
            [chain] = Index.paths(index, event)
            {event, chain}
          end)

  def steps(event, opts \\ []) do
    for %{source: {:skill, key}} = action <- Map.fetch!(@steps, event) do
      {instruction, suggestions} = describe(key, opts)

      Sequence.step(key, action.produces, instruction,
        needs: action.requires,
        spends: action.consumes,
        suggestions: suggestions
      )
    end
  end

  defp describe("SkillGemWolfPounce", _) do
    {"Pounce on the target. With no other Mark socketed, the highest rarity enemy hit gets Predator’s Mark.", []}
  end

  defp describe("SkillGemWolfCrossSlash", _) do
    {"Aim both gouges at that marked enemy to activate the Mark and create an extra shockwave.",
     [{"SupportGemMagnifiedEffect", "35% increased area of effect for the two gouges."}]}
  end

  defp describe("SkillGemEssenceDrain", _) do
    {"Hit the target with Essence Drain to inflict a chaos damage over time debuff.", []}
  end

  defp describe("SkillGemDarkEffigy", _) do
    {"Place the totem in range. Refresh Essence Drain before the debuff expires.",
     [{"SupportGemPersistence", "30% more duration keeps the totem active longer."}]}
  end

  defp describe("SkillGemFrostbolt", _), do: {"Send the bolt towards the target. It explodes on terrain.", []}

  defp describe("SkillGemIceNova", opts) do
    {"Aim near the travelling bolt to centre the wave on it. This works without Freeze.",
     Keyword.fetch!(opts, :suggestions)}
  end

  defp describe("SkillGemEarthquake", _) do
    {"Use a mace to leave a patch of Jagged Ground. Check the patch limit first.", []}
  end

  defp describe("SkillGemShockwaveTotem", opts) do
    {"Place the totem so a slam hits the patch before it detonates. Create a fresh patch for the next eruption.",
     Keyword.fetch!(opts, :suggestions)}
  end

  defp describe("SkillGemVolcano", opts) do
    volcano = Keyword.fetch!(opts, :base)
    {volcano.instruction, volcano.suggestions}
  end

  defp describe("SkillGemRollingMagma", _) do
    {"With a talisman, become a Wyvern. Land a bounce on the active volcano. This impact counts as a slam and triggers another spray.",
     [{"SupportGemPrimalArmament", "20% more elemental damage for Rolling Magma. The volcano is a separate spell."}]}
  end
end
