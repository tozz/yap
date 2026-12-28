defmodule Yap.Explore.WeaponSets.Options do
  @moduledoc """
  Generate a bounded set of changes. Start from the desired payoff, find
  attacks that can provide it and only then choose how to equip them.
  """
  alias Yap.Calculations.{Chains, Progression, Requirements}
  alias Yap.Calculations.Chains.{Mirage, Orbit, Validation}
  alias Yap.Calculations.Synergies.{Evidence, Links}
  alias Yap.Explore.Availability
  alias Yap.Explore.WeaponSets.{Specialize, Supply}

  def list(ctx) do
    bow = Supply.bow(ctx)
    skills = Enum.map(ctx.state["skills"] || [], & &1["id"])
    kinds = for kind <- [:decay, :vortex], relevant?(ctx, kind, bow), do: kind

    paths =
      for kind <- kinds,
          attack <- candidates(ctx, kind, skills),
          set <- ctx.sets,
          direction <- directions(ctx, set, kind, attack, bow),
          do: direction

    shared = [
      %{
        action: :branches,
        set: nil,
        group: :tree,
        title: "Plan shared and set passives",
        detail: "Use the jobs above and your saved goal weights."
      }
    ]

    mirages =
      for %{action: {:chain, :vortex, key, id, id}} = path <- paths,
          ctx.state["ascendancy"] == "Ranger1" and not is_map_key(ctx.state["allocated"], "5817") do
        %{
          path
          | action: {:mirage, key, id},
            title: path.title <> " + Mirage",
            detail: "Connect Mirage Deadeye and check its separate socket."
        }
      end

    paths = Enum.flat_map(paths, &with_blades(ctx, &1))
    paths ++ mirages ++ repairs(ctx) ++ shared
  end

  defp with_blades(ctx, %{action: {:chain, :decay, "SkillGemWhirlingBlades", set, set}} = path) do
    if ctx.gems[Orbit.consumer()] && Progression.required(ctx.gems[Orbit.consumer()]) <= ctx.ws.level do
      [
        path,
        %{
          path
          | action: {:orbit, set},
            title: "Impale → Blade Vortex → Dreamer's Wrath",
            detail: "Throw knives and extract their Impales to build Decay on a living enemy."
        }
      ]
    else
      [path]
    end
  end

  defp with_blades(_, path), do: [path]

  # Reserve a shortlist for same-set attacks. Socketed ammunition and
  # thrown spears are additional swap experiments, never bow replacements.
  defp candidates(ctx, kind, skills) do
    weapons =
      case kind do
        :vortex -> []
        :decay -> Availability.required_weapons(ctx.ws.availability, ctx.picker)
      end

    all = Chains.discover(kind, ctx.gems, ctx.revision, ctx.ws.level, skills, weapons)
    local = Enum.filter(all, &(kind != :vortex or "Bow" in &1.weapons))
    Enum.uniq_by(Enum.take(local, 5) ++ Enum.filter(all, &(&1.key in skills)), & &1.key)
  end

  defp relevant?(ctx, :decay, _), do: ctx.state["ascendancy"] == "Monk3"

  defp relevant?(ctx, :vortex, bow) do
    not is_nil(bow) and
      (ctx.state["ascendancy"] == "Ranger1" or bow in ctx.ws.availability.required or
         Enum.any?(ctx.ws.items, fn {_, item} -> item["item"] == bow end) or
         Enum.any?(ctx.state["gear"] || %{}, fn {_, item} -> item["item"] == bow end) or
         Enum.any?(ctx.sets, fn set ->
           Enum.any?(set.skills, fn skill ->
             Enum.any?(ctx.gems[skill.key]["parts"], &("Bow" in &1["types"]))
           end)
         end))
  end

  defp directions(ctx, set, kind, attack, bow) do
    required = if kind == :vortex, do: bow

    same =
      if is_nil(required) or "Bow" in attack.weapons do
        hand = Supply.options(ctx, set.id, attack.weapons, required)

        description =
          case hand do
            [%{level: level, name: name} | _] when level > ctx.ws.level ->
              "#{name} · Requires level #{level}"

            _ when not is_nil(required) ->
              "The Flame of Hope"

            _ ->
              "Herald of the Dreamer · #{Enum.join(attack.weapons, " or ")}"
          end

        option = %{
          action: {:chain, kind, attack.key, set.id, set.id},
          set: set.id,
          group: :chain,
          title: if(kind == :decay, do: "#{attack.name} → Dreamer's Wrath", else: "Blazing Vortex → #{attack.name}"),
          detail: description,
          hands: hand
        }

        [option]
      else
        []
      end

    cross =
      for source <- ctx.ids,
          kind == :vortex and source != set.id,
          match?({:ok, _}, Validation.source(kind, ctx.combat[source])),
          Enum.any?(set.skills, &(&1.key == attack.key and is_nil(&1.reason))) do
        %{
          action: {:chain, kind, attack.key, source, set.id},
          set: set.id,
          group: :chain,
          title: "Swap into #{attack.name}",
          detail: "Place a vortex on set #{source}. Carry-over needs in-game verification.",
          hands: [:current]
        }
      end

    same ++ cross
  end

  defp repairs(ctx) do
    hand_changes =
      for set <- ctx.sets, slot <- ["main" <> set.id, "off" <> set.id, "body"], copy <- swaps(ctx, set, slot) do
        label = if copy.label in [nil, ""], do: copy.name, else: "#{copy.name} · #{copy.label}"

        %{
          action: {:equip, set.id, slot, copy.instance},
          set: set.id,
          group: :equipment,
          title: label,
          detail: hand(slot),
          hands: [copy]
        }
      end

    sockets =
      for row <- ctx.state["skills"] || [],
          gem = ctx.gems[row["id"]],
          set <- ctx.sets,
          not Enum.any?(set.skills, &(&1.key == row["id"])) do
        %{
          action: {:enable, set.id, row["id"]},
          set: set.id,
          group: :skill,
          title: "Enable #{gem["name"]}",
          detail: "Keep the existing sockets and links."
        }
      end

    companion =
      if Enum.any?(ctx.sets, &(&1.cost.companions != [])) or ctx.settings["keep"] in ["two", "three"] do
        if not is_map_key(ctx.state["allocated"], "41861") and
             ctx.tree.nodes["41861"]["name"] == "Trusted Kinship" do
          [
            %{
              action: :kinship,
              set: nil,
              group: :tree,
              title: "Connect Trusted Kinship",
              detail: "Two companion types on every set. Check the reservation change."
            }
          ]
        else
          []
        end
      else
        []
      end

    alternatives = Enum.flat_map(hand_changes, &restrict(ctx, &1))
    companion ++ spread(ctx) ++ sockets ++ alternatives ++ hand_changes
  end

  # A new hand can unlock its own attack while disabling a shared socket.
  # Offer a separate choice only if each affected row remains usable
  # elsewhere. The bare swap stays available for comparison.
  defp restrict(ctx, %{action: {:equip, set, "main" <> _ = slot, instance}, hands: [item]} = swap) do
    current = ctx.combat[set]
    proposed = Map.put(current.items, slot, item)

    keys =
      for {_, row} <- current.skills,
          {:missing, _} <- [Requirements.weapon(row.main["active_skill"], proposed, set, current.totals)],
          not Enum.any?(ctx.gems[row.key]["parts"], &("ReserveInAllSets" in &1["types"])),
          Enum.any?(ctx.sets, &(&1.id != set and is_map_key(&1.capabilities, "skill:" <> row.key))),
          do: row.key

    case Enum.sort(keys) do
      [] ->
        []

      keys ->
        names = Enum.map_join(keys, ", ", &ctx.gems[&1]["name"])

        [
          %{swap | action: {:restrict, set, slot, instance}, detail: "Keep #{names} on the other sets only."}
          |> Map.put(:restrict, keys)
        ]
    end
  end

  defp restrict(_, _), do: []

  defp swaps(ctx, set, slot) do
    Supply.copies(ctx, slot, set.id)
    |> Enum.filter(&(slot != "body" or :two_companions in &1.flags))
    |> Enum.sort_by(
      &{Enum.all?(&1.flags, fn stat -> stat not in [:two_companions, :distinct_companions] end), &1.level, &1.id,
       &1.instance}
    )
    |> Enum.take(5)
  end

  defp hand("body"), do: "Owned · Body armour in all sets"
  defp hand("main" <> _), do: "Owned · Main hand"
  defp hand(_), do: "Owned · Off hand"

  defp spread(ctx) do
    key = "SkillGemHeraldOfPlague"
    sets = Enum.map(Enum.filter(ctx.sets, &(&1.job == "packs")), & &1.id)
    rows = ctx.state["skills"] || []
    current = Enum.find(rows, &(&1["id"] == key))
    scope = if sets == ctx.ids, do: "all", else: Enum.join(sets)
    relevant = current || Enum.any?(ctx.sets, fn set -> Enum.any?(set.skills, &(&1.key == "SkillGemViperStrike")) end)

    if not is_nil(relevant) and relevant != false and sets != [] and current["set"] != scope and
         key in Evidence.verified(ctx.gems, ctx.revision, [key]) do
      [
        %{
          action: {:spread, scope},
          set: nil,
          group: :skill,
          title: "Reserve Herald of Plague for packs",
          detail: "Spread requires a poisoned kill near other enemies. No benefit against a lone boss."
        }
      ]
    else
      []
    end
  end

  def empty(ctx) do
    %{
      state: ctx.state,
      swaps: [],
      fit_slot: nil,
      target: nil,
      rows: nil,
      revision: ctx.revision,
      focus: nil,
      save?: true
    }
  end

  def edit(ctx, %{action: :branches}) do
    with {:ok, state} <- Specialize.plan(ctx), do: {:ok, %{empty(ctx) | state: state}}
  end

  def edit(ctx, %{action: :kinship}) do
    with {:ok, state} <- Specialize.connect(ctx, "41861"), do: {:ok, %{empty(ctx) | state: state}}
  end

  def edit(ctx, %{action: {:equip, _, slot, _}, set: set, hands: [hand]}) do
    focus = if slot != "body", do: set
    {:ok, %{empty(ctx) | swaps: [hand], fit_slot: slot, focus: focus}}
  end

  def edit(ctx, %{action: {:restrict, set, slot, instance}, restrict: keys} = option) do
    with {:ok, swap} <- edit(ctx, %{option | action: {:equip, set, slot, instance}}) do
      rows =
        for row <- ctx.state["skills"] do
          if row["id"] in keys do
            active = Enum.filter(ctx.ids -- [set], &(Links.active([row], &1) != []))
            %{row | "set" => Enum.join(active)}
          else
            row
          end
        end

      sockets(ctx, swap, rows)
    end
  end

  def edit(ctx, %{action: {:enable, set, key}}), do: assign(ctx, empty(ctx), key, set)

  def edit(ctx, %{action: {:orbit, set}} = option) do
    with {:ok, change} <- edit(ctx, %{option | action: {:chain, :decay, Orbit.producer(), set, set}}) do
      sockets(ctx, change, Links.assign(change.rows, Orbit.consumer(), ctx.gems, set, "3" in ctx.ids))
    end
  end

  def edit(ctx, %{action: {:spread, scope}}) do
    key = "SkillGemHeraldOfPlague"
    rows = ctx.state["skills"] || []
    row = Enum.find(rows, &(&1["id"] == key))

    updated =
      if row do
        Enum.map(rows, fn r -> if r == row, do: %{row | "set" => scope}, else: r end)
      else
        rows ++ [%{"id" => key, "supports" => [], "set" => scope}]
      end

    sockets(ctx, empty(ctx), updated)
  end

  def edit(ctx, %{action: {:mirage, key, set}} = option) do
    with {:ok, state} <- Specialize.connect(ctx, "5817") do
      edit(%{ctx | state: Map.merge(ctx.state, state)}, %{option | action: {:chain, :vortex, key, set, set}})
    end
  end

  def edit(ctx, %{action: {:chain, kind, key, from, to}, hands: hands}) do
    with {:ok, state} <- ensure_grant(ctx, kind),
         {:ok, edit} <- assign(ctx, %{empty(ctx) | state: state, save?: from == to}, key, to) do
      case hands do
        [] ->
          {:error, "No compatible weapon is available under your item rules."}

        [:current | _] ->
          {:ok, %{edit | fit_slot: "main" <> to}}

        [%{instance: nil, level: level} = hand | _] when level > ctx.ws.level ->
          {:error, "#{hand.name} requires level #{level}. Your equipment level is #{ctx.ws.level}."}

        [%{instance: nil} = hand | _] ->
          available = ctx.ws.availability.mode != :ssf or not String.starts_with?(hand.id, "unique:")
          {:ok, %{edit | target: hand, fit_slot: hand.slot, save?: edit.save? and available}}

        [hand | _] ->
          {:ok, %{edit | swaps: [hand], fit_slot: hand.slot}}
      end
    end
  end

  defp ensure_grant(ctx, :decay) do
    if Chains.identify(ctx.combat["1"].input) do
      {:ok, ctx.state}
    else
      Specialize.connect(ctx, "34817")
    end
  end

  defp ensure_grant(ctx, _), do: {:ok, ctx.state}

  defp assign(ctx, edit, key, set) do
    rows = Links.assign(ctx.state["skills"] || [], key, ctx.gems, set, "3" in ctx.ids)
    sockets(ctx, %{edit | focus: set}, rows)
  end

  defp sockets(ctx, edit, rows) do
    with true <- length(rows) <= 9 or {:error, "Free a skill row first. This change needs more than nine."},
         :ok <- Progression.check(rows, ctx.gems, ctx.ws.level) do
      {:ok, %{edit | rows: rows}}
    else
      {:error, {:skill_level, name, level}} -> {:error, "#{name} needs level #{level}."}
      error -> error
    end
  end

  def verify(%{action: {:orbit, set}}, edit, combat) do
    with {:ok, steps, notes} <- verify(%{action: {:chain, :decay, Orbit.producer(), set, set}}, edit, combat),
         {:ok, proof} <- Orbit.check(combat[set]) do
      {:ok, Orbit.steps(steps),
       notes ++
         [
           "Each extracted blade lasts up to #{proof.max_hits} hits against a boss at rank #{proof.rank}. Check your channel time and blade contacts in Combat."
         ]}
    end
  end

  def verify(%{action: {:mirage, key, set}}, edit, combat) do
    case Mirage.target(combat[set], key) do
      nil -> {:error, "No verified bow attack and separate Mirage socket are available."}
      _ -> verify(%{action: {:chain, :vortex, key, set, set}}, edit, combat)
    end
  end

  def verify(%{action: {:chain, kind, key, from, to}}, edit, combat) do
    with {:ok, path} <- Validation.check(kind, combat[from], combat[to], key) do
      mirage = if kind == :vortex and from == to, do: Mirage.target(combat[to], key)

      conditions =
        for line <- [
              if(mirage, do: Mirage.instruction(mirage)),
              path.condition,
              if(path.cross?,
                do:
                  "A vortex persisting after a weapon swap is unverified. Use one bow for both actions to avoid relying on it."
              ),
              if(kind == :decay,
                do: "Count only successful hits on a living enemy. The explosion cannot inflict Decay."
              ),
              if(not path.repeated and kind == :decay, do: "This attack has no verified repeat on a single target."),
              if(edit.target && not edit.save?,
                do: "This unique is a possible drop in SSF. You can save the setup once you own it."
              )
            ],
            is_binary(line),
            do: line

      {:ok, path.steps, conditions}
    end
  end

  def verify(%{action: :kinship}, _, combat) do
    if Enum.all?(combat, fn {_, c} ->
         Enum.any?(c.report.effects, &(&1.stat == :two_companions and &1.source.key == "41861"))
       end) do
      {:ok, [], ["Trusted Kinship changes reservation efficiency. Check both sets before activating companions."]}
    else
      {:error, "This export cannot verify the companion permission."}
    end
  end

  def verify(%{action: {:equip, set, slot, _}}, _, combat) do
    if is_map_key(combat[set].items, slot) do
      {:ok, [], []}
    else
      reasons = combat[set].report.blocked[slot] || ["Equipment requirements could not be verified."]
      {:error, Enum.join(reasons, " ")}
    end
  end

  def verify(%{action: {:restrict, set, slot, instance}, detail: detail}, edit, combat) do
    with {:ok, _, _} <- verify(%{action: {:equip, set, slot, instance}}, edit, combat) do
      {:ok, [], [detail]}
    end
  end

  def verify(%{action: {:spread, _}}, _, _) do
    {:ok, [], ["Check Spirit and whether you can poison and kill nearby enemies. A spread is not a new damaging hit."]}
  end

  def verify(_, _, _), do: {:ok, [], []}
end
