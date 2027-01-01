defmodule Yap.Explore.CharacterPlan.Projectiles do
  @moduledoc """
  Work backwards from a burst or a copied projectile. Keep the unassisted
  attack, the socketed setup and the item grant as separate hypotheses.
  None of these requires a particular class, item selection or guide.
  """
  alias Yap.Calculations.{Equipment, Requirements}
  alias Yap.Calculations.Mechanics.Index
  alias Yap.Explore.CharacterPlan.{Discovery, Draft, Partnerships, Sequences, Style}

  def expand(%{draft: %{mechanic: nil, grant: nil} = d} = ctx, candidates, direction, weights)
      when d.synergy in [nil, :lightning_arrow] and d.weapon in [nil, "bow"] and
             d.style in [nil, "ranged", "area", "hybrid"] and is_binary(d.ascendancy) do
    {index, opts} = Discovery.query(ctx)
    pool = Style.index(ctx)
    fields = for %{source: {:skill, id}} <- Index.sources(index, :interception), id in d.skills, do: id
    requested = d.synergy == nil and fields != [] and Enum.all?(d.skills -- fields, &Partnerships.utility?(pool, &1))

    # A player choosing just the payoff should still see its producer.
    # An explicit focus retains its own recipe and socket constraints.
    rods =
      for [%{source: {:skill, setup}}, %{source: {:skill, shot}}] <- Index.paths(index, :rod_burst, opts),
          d.synergy == nil and (requested or shot in d.skills or setup in d.skills),
          Enum.all?([setup, shot], &eligible?(d, pool[&1])),
          dir = Sequences.attach(d, direction.(ctx, shot, d.ascendancy), :lightning_arrow, :rod),
          Style.matches?(ctx, dir) and Style.possible?(ctx, dir),
          do: dir

    candidates = Enum.uniq(rods ++ candidates)

    # A field can also be the only skill the player named. Start from
    # its consumers, including receivers that need a separate action.
    # Only complete paths are added to the player's original options.
    payloads =
      if requested do
        shots =
          for %{source: {:skill, id}, consumes: consumes} <- Index.sources(index, :copied_projectile),
              :interception in consumes,
              eligible?(d, pool[id]),
              uniq: true,
              do: id

        anchors = put_in(ctx.draft.skills, shots)
        singles = Enum.map(shots, &direction.(ctx, &1, d.ascendancy))
        Enum.uniq(candidates ++ singles ++ Partnerships.suggestions(anchors, weights))
      else
        candidates
      end

    copies =
      for goal <- [:copied_projectile, :copied_beam, :cloud_blast],
          path <- Index.paths(index, goal, opts),
          setup = Enum.find(path, &(:interception in &1.produces)),
          fields == [] or setup.source in Enum.map(fields, &{:skill, &1}),
          %{source: {:skill, key}} = shot <- [Enum.find(path, &(:interception in &1.consumes))],
          skills = for(%{source: {:skill, id}} = step <- path, step != setup, do: id),
          Enum.all?(skills, &eligible?(d, pool[&1])),
          available?(ctx, setup.source, pool),
          dir <- payloads,
          carries?(dir, goal, key) and Enum.sort(dir.skills) == Enum.sort(skills),
          payoff = if(goal == :copied_projectile, do: List.last(shot.produces), else: goal),
          variant <- versions(ctx, pool, dir, setup, key, payoff),
          Style.matches?(ctx, variant) and Style.possible?(ctx, variant),
          do: variant

    # The required-bow graph predates multi-action follow-ups. When the
    # same attack has a timed path, fit it once, including any optional
    # Mirage. A failed payment must not reappear as an untimed version.
    paid = for %{copy: %{source: {:unique, _}, attack: id}} <- copies, into: MapSet.new(), do: id

    original =
      Enum.reject(candidates, fn
        %{chain: :vortex, skills: [id | _]} -> fields != [] or id in paid
        _ -> false
      end)

    original ++ Enum.uniq(copies)
  end

  def expand(_, candidates, _, _), do: candidates

  def steps(ctx, %{copy: copy} = dir, primary) do
    placement =
      case copy.source do
        {:skill, id} ->
          %{
            skill: id,
            name: ctx.gems[id]["name"],
            instruction: "Place the tornado in the path of your shots.",
            links: []
          }

        {:unique, _} ->
          %{
            skill: "Blazing Vortex",
            name: "Blazing Vortex",
            instruction: "Use the bow to place vortices in the firing line.",
            links: []
          }
      end

    aim = "Aim the outgoing arrow through #{placement.name}. "

    if primary do
      steps =
        Enum.map(primary.steps, fn
          %{skill: id} = step when id == copy.attack -> %{step | instruction: aim <> step.instruction}
          step -> step
        end)

      List.insert_at(steps, Enum.find_index(steps, &(&1.skill == copy.attack)) || 0, placement)
    else
      release =
        case copy.payoff do
          :timed_copy -> "Release with Perfect Timing for an explosion on impact."
          :copied_cone -> "Aim for the front of a pack to spread shards behind it."
          :cloud_blast -> "Keep the cloud within reach of the Detonator."
          _ -> "Check how many copies reach the target."
        end

      ready =
        if copy.payoff == :copied_beam do
          key = "SkillGemLightningRod"

          %{
            skill: key,
            name: ctx.gems[key]["name"],
            instruction: "Plant rods near the target before shooting.",
            links: []
          }
        end

      shot = %{skill: copy.attack, name: ctx.gems[copy.attack]["name"], instruction: aim <> release, links: []}

      follow =
        if copy.payoff == :cloud_blast do
          key = copy.receiver.payoff
          %{skill: key, name: ctx.gems[key]["name"], instruction: "Charge fully and detonate a live cloud.", links: []}
        end

      [first | rest] = List.wrap(ready) ++ [shot] ++ List.wrap(follow)

      if dir[:swap] do
        setup = %{placement | instruction: "Set I · " <> placement.instruction}
        switched = %{first | instruction: "Switch to Set II. " <> first.instruction}
        [setup, switched | rest]
      else
        [placement, first | rest]
      end
    end
  end

  defp eligible?(d, %{minimum: n}) when is_integer(n), do: n <= d.level
  defp eligible?(_, _), do: false

  defp available?(ctx, {:skill, id}, pool), do: eligible?(ctx.draft, pool[id])

  defp available?(ctx, {:unique, id}, _) do
    with {:ok, %{reviewed: true, type: "Bow"} = bow} <- Equipment.describe(ctx.gear, id) do
      Requirements.verifiable?(bow) and bow.requirements.level <= ctx.draft.level
    else
      _ -> false
    end
  end

  defp carries?(%{chain: _}, _, _), do: false
  defp carries?(%{swap: _}, _, _), do: false
  defp carries?(%{grant: _}, _, _), do: false
  defp carries?(%{discovery: _}, _, _), do: false
  defp carries?(%{pair: %{event: :gas_cloud, source: key}}, :cloud_blast, key), do: true
  defp carries?(%{sequence: {:lightning_arrow, :rod}, skills: [key | _]}, :copied_beam, key), do: true
  defp carries?(%{skills: [key]}, :copied_projectile, key), do: true
  defp carries?(_, _, _), do: false

  defp versions(ctx, pool, dir, setup, key, payoff) do
    d = ctx.draft
    shot = ctx.gems[key]["name"]
    origin = setup.source
    copy = %{source: origin, attack: key, payoff: payoff, receiver: dir[:pair]}

    {name, skills, note} =
      case origin do
        {:unique, _} ->
          {"Blazing Vortex", dir.skills, "#{setup.name} grants Blazing Vortex and Avatar of Fire."}

        {:skill, id} ->
          {setup.name, Enum.uniq(dir.skills ++ [id]), "A copied projectile cannot be copied again by #{setup.name}."}
      end

    follow =
      cond do
        dir[:pair] -> " Aim the fully charged Detonator at a live cloud."
        payoff == :copied_cone -> " Aim through the front of a pack to spread shards behind the target."
        payoff == :timed_copy -> " Release with Perfect Timing for the explosion."
        true -> ""
      end

    title = if dir.skills == [key], do: shot, else: dir.title
    prepare = if payoff == :copied_beam, do: "Plant a rod near the target. ", else: ""

    base =
      %{
        dir
        | skills: skills,
          title: title <> " · " <> name,
          play: "#{prepare}Place #{name}, then fire #{shot} into it.#{follow}",
          switch:
            note <> " Only outgoing shots can be intercepted. Check the range and the number of copies that connect."
      }
      |> Map.put(:copy, copy)

    # Switching can remove a weapon-local restriction. Keep this as a
    # conditional alternative. A required weapon belongs on both sets.
    # Share requested utilities just like optional ones, keeping the
    # attack and its receiver together on the shooting set.
    extra = d.skills -- dir.skills

    if match?({:unique, _}, origin) and d.campaign > 0 and Enum.all?(extra, &Partnerships.utility?(pool, &1)) and
         elem(origin, 1) not in d.availability.required and
         Map.get(Draft.effects(ctx, Draft.objective(d)), :only_fire, 0) <= 0 do
      split = %{
        "1" => %{skill_duration: 8, cooldown: 8, area_of_effect: 6, fire_damage: 6},
        "2" => Map.put(dir.weights, :projectile_damage, 8)
      }

      swap =
        base
        |> Map.delete(:sequence)
        |> Map.merge(%{
          swap: split,
          pair: %{event: :interception, source: setup.origin, payoff: key},
          placements: Map.merge(Map.new(dir.skills, &{&1, "2"}), Map.new(extra, &{&1, "all"})),
          title: base.title <> " · Weapon swap",
          play:
            "Place #{name} with #{setup.name} on Set I. Switch to Set II. #{prepare}Fire #{shot} through the vortex.#{follow}"
        })

      [base, swap]
    else
      [base]
    end
  end
end
