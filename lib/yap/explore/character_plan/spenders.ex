defmodule Yap.Explore.CharacterPlan.Spenders do
  @moduledoc """
  Backchain from Glory spenders to a common first attack. Keep the
  one-spender plans when a second skill, a passive or a socket is out
  of reach. Each fitted alternative must fund its own activations.
  """
  alias Yap.Calculations.Interactions.Spenders, as: Cycle
  alias Yap.Calculations.Mechanics.{Index, SkillHit}
  alias Yap.Explore.CharacterPlan.{Discovery, Draft, Hands, Style}

  def expand(%{draft: %{mechanic: nil, grant: nil, synergy: nil} = d} = ctx, candidates, direction)
      when d.weapon in [nil, "sword"] and d.style in [nil, "melee", "area", "hybrid"] and is_binary(d.ascendancy) do
    {index, opts} = Discovery.query(ctx)
    pool = Style.index(ctx)

    # A required spender will be fitted even if it is absent from a
    # proposed cycle. Reject that incomplete cycle before routing it.
    required =
      for goal <- [:charged_bolts, :attached_disk],
          %{source: {:skill, id}} <- Index.sources(index, goal),
          id in d.skills,
          do: id

    # A shared hit can be credited to both skills. Never turn two
    # different attack sockets into a single paid attack.
    options =
      for {count, path} <- paths(ctx, index, opts, pool),
          {key, charge, consumers} <- openings(path),
          ids = for(%{source: {:skill, id}} <- path, do: id),
          length(consumers) == count,
          d.skills == [] or Enum.any?(ids, &(&1 in d.skills)),
          required -- ids == [],
          Enum.all?(ids, &(pool[&1] && pool[&1].minimum <= d.level)),
          target = %{
            builder: key,
            disk: recipient(consumers, :attached_disk),
            storm: recipient(consumers, :charged_bolts),
            charge: charge
          },
          variant <- versions(ctx, index, opts, target),
          dir = plan(ctx, direction, variant),
          Style.matches?(ctx, dir) and Style.possible?(ctx, dir),
          do: dir

    # A requested attack can keep a spender as a secondary socket.
    # Leading with that spender requires a proven, paid cycle even
    # when the player has already supplied a possible opening attack.
    leads = Enum.reject(candidates, &(List.first(&1.skills) in required))
    leads ++ options
  end

  def expand(_, candidates, _), do: candidates

  defp paths(ctx, index, opts, pool) do
    intrinsic =
      for goals <- [[:charged_bolts, :attached_disk], [:attached_disk], [:charged_bolts]],
          path <- Index.paths(index, goals, opts),
          do: {length(goals), path}

    # A measured weapon or pinned passive can enable a second spender.
    # This evidence belongs to the draft, never the shared patch index.
    # The final hands, links and timing must still produce a bolt.
    base = Draft.effects(ctx, Draft.objective(ctx.draft))

    profiles =
      case Hands.damage_profiles(ctx, "sword") do
        [] -> [base]
        rolls -> Enum.map(rolls, &Map.put(base, :weapon_damage, &1))
      end

    supplied = Keyword.put(opts, :available, [:melee_shock])

    fitted =
      for {event, count} <- [attached_disk: 2, attack_glory: 1],
          path <- Index.paths(index, [event, :charged_bolts], supplied),
          not Enum.any?(path, &(:melee_shock in &1.produces)),
          {key, charge, _} <- openings(path),
          is_nil(charge) or event == :attached_disk,
          hit = pool[key][:hit],
          Enum.any?(profiles, &SkillHit.shock?(hit, SkillHit.damage(hit, &1), &1)),
          do: {count, path}

    intrinsic ++ fitted
  end

  defp openings([%{source: {:skill, key}} | rest]), do: [{key, nil, rest}]

  defp openings([
         %{source: {:unique, item}, name: name, produces: [:engage_parry]},
         %{source: {:skill, key}, produces: [:frenzy_charges]},
         %{source: {:skill, skill}, consumes: [:frenzy_charges], produces: [event | _]} | rest
       ])
       when event in [:frenzy_strikes, :frenzy_disks] do
    [{key, %{item: item, name: name, skill: skill, event: event}, rest}]
  end

  defp openings(_), do: []

  defp recipient(path, goal) do
    Enum.find_value(path, fn
      %{source: {:skill, id}, produces: events} -> if goal in events, do: id
      _ -> nil
    end)
  end

  defp versions(%{draft: d}, index, opts, target) do
    bonuses =
      for [builder, %{source: {:ascendancy, id}, modifies: %{choice: choice}}] <- Index.paths(index, :stun_disk, opts),
          builder.source == {:skill, target.builder},
          target.disk != nil and d.ascendancy_points >= 2,
          Map.get(d.pins, id, choice) == choice,
          do: Map.put(target, :pin, {id, choice})

    bonuses ++ [target]
  end

  defp plan(ctx, direction, target) do
    # Keep the primary payoff at the head of the socket list. The
    # player's opening attack is a separate step on the encounter clock.
    ids = Enum.reject([target.disk, target.storm, target.builder, target.charge[:skill]], &is_nil/1)
    [lead | others] = Enum.map(ids, &direction.(ctx, &1, ctx.draft.ascendancy))
    name = ctx.gems[target.builder]["name"]

    weights =
      Enum.reduce(others, lead.weights, fn other, weights ->
        Map.merge(weights, other.weights, fn _, a, b -> max(a, b) end)
      end)

    # The charged bolts are projectiles even when the attack that
    # supplies Glory is a melee strike without Readied Stance.
    weights = if target.storm, do: Map.put_new(weights, :projectile_damage, 6), else: weights

    steps = [
      opening(target, name),
      if(target.storm,
        do: Cycle.shock_instruction(target.builder, name) <> " to charge Shock and Awe. Keep striking to trigger bolts."
      ),
      if(target.disk, do: "Build Sandblast with attack hits, then stay close while its disc spins.")
    ]

    note =
      if target[:pin] do
        "Heavy Stuns trigger Sand of the Dunes. Create discs during Sandblast to extend its duration."
      else
        "Each skill builds Glory separately. It needs to finish before it can charge again."
      end

    title = Enum.map_join(ids, " · ", &ctx.gems[&1]["name"])
    title = if target[:pin], do: title <> " · Sand of the Dunes", else: title

    %{
      lead
      | skills: ids,
        weights: weights,
        play: Enum.join(Enum.reject(steps, &is_nil/1), " "),
        title: title,
        switch: note
    }
    |> Map.put(:glory, target)
  end

  defp opening(%{charge: nil, storm: nil}, name), do: "Build Glory with #{name}."
  defp opening(%{charge: nil}, _), do: nil

  defp opening(%{charge: charge}, name) do
    "Equip #{charge.name} in your off hand. Hit the same enemy twice with #{name} to gain Frenzy Charges."
  end

  def pin(goal, %{glory: %{pin: {id, choice}}}), do: %{goal | pins: Map.put_new(goal.pins, id, choice)}
  def pin(goal, _), do: goal

  def steps(ctx, cycle) do
    name = ctx.gems[cycle.builder]["name"]

    charge =
      [
        if(cycle.charge, do: opening(cycle, name)),
        if(cycle.storm, do: Cycle.shock_instruction(cycle.builder, name) <> "."),
        if(is_nil(cycle.charge) and is_nil(cycle.storm), do: "Keep hitting enemies to charge Sandblast.")
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")

    actions = [
      {cycle.builder, charge},
      {if(cycle.charge[:event] == :frenzy_strikes, do: cycle.charge.skill),
       "Spend the charges to strike nearby targets. Repeat the setup to gain more."},
      {cycle.storm, "Spend its Glory when ready. Melee hits during the buff can trigger Charged Bolts."},
      {cycle.disk, "Spend its own Glory when ready. Move with the target to keep it inside the disc."},
      {if(cycle.charge[:event] == :frenzy_disks, do: cycle.charge.skill),
       "Spend a Frenzy Charge while Sandblast is active to create extra discs and extend it."}
    ]

    for {id, text} <- actions, id, do: %{skill: id, name: ctx.gems[id]["name"], instruction: text, links: []}
  end
end
