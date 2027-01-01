defmodule Yap.Explore.Combat do
  @moduledoc """
  Construct both sides of a comparison from the account workspace or a
  generated direction. Proposals are values retained by LiveView, never
  submitted build, item or calculation data.
  """
  alias Yap.{Calculations, Explore, Gems}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Progression
  alias Yap.Calculations.Target
  alias Yap.Calculations.Combat.{Attack, Roster, Settings}
  alias Yap.Explore.{CharacterPlan, Routing, Trial, WeaponSets}

  @sets %{"1" => "Set I", "2" => "Set II", "3" => "Set III"}
  @rotation {"Attack and rotation", "rotation"}
  @change {"Current and proposed", "change"}

  @max_fields Settings.max_fields()
  def run(ws, at, set, source, params) when is_map(params) and map_size(params) <= @max_fields do
    ids = Explore.sets(ws, at)
    menu = comparisons(source, ids, set)
    params = benchmark(source, set, menu, params)
    value = Map.get(params, "against", elem(hd(menu), 1))

    with true <- set in ids and List.keymember?(menu, value, 1),
         {:ok, first, second} <- pair(ws, at, set, source, value, params),
         params = sequence_inputs(source, value, params),
         replay? = match?(%Routing{target: {:combat, ^set}}, source),
         run = fn -> Calculations.Combat.compare(first, second, mode(value), params, preferred(source), replay?) end,
         {:ok, result} <- if(params["recommend"] == "true", do: Routing.exclusive(run), else: run.()) do
      {:ok, Map.merge(result, %{against: value, menu: menu})}
    else
      false -> {:error, :invalid}
      {:error, _} = error -> error
    end
  end

  def run(_, _, _, _, _), do: {:error, :invalid}

  # Initially show the very same two rotations that established the
  # ranking. Subsequent comparisons use only the edited form fields.
  defp benchmark(
         %CharacterPlan{encounter: %{fight: %{metric: :attack, assumptions: timing}}, draft: draft},
         _,
         _,
         params
       )
       when map_size(params) == 0 do
    ms = if timing[:assumed_speed], do: "", else: to_string(timing[:weapon_ms] || timing.action_ms)
    Map.put(assumptions(draft), "attack_ms", ms)
  end

  defp benchmark(%CharacterPlan{draft: draft}, _, _, params) when map_size(params) == 0 do
    assumptions(draft)
  end

  defp benchmark(%Routing{target: {:combat, set}} = route, set, menu, params) when map_size(params) == 0 do
    case Target.result(route) do
      %{before: %{status: :known} = a, after: b} ->
        if List.keymember?(menu, "change", 1) do
          left = strategy(a)
          # A direct swap can disable a required attack. Keep the saved
          # encounter on the left and show that same attack as unavailable.
          right =
            if b.status == :known do
              strategy(b)
            else
              Map.merge(Roster.clear_observations(left), b[:party] || %{})
            end

          for {original, other} <- [attack: :other, attack_ms: :other_ms] ++ Settings.observations(),
              value = right[to_string(original)],
              into: left,
              do: {to_string(other), value}
        else
          Map.get(b, :inputs, a.inputs)
        end

      _ ->
        params
    end
  end

  defp benchmark(_, _, _, params), do: params

  defp strategy(%{kind: :direct, inputs: inputs}), do: Map.put(inputs, "strategy", "direct")
  defp strategy(result), do: result.inputs

  # A separate Blade Vortex socket does not add a channel to the
  # three-step proposal. The player can still opt into it explicitly.
  defp sequence_inputs(%WeaponSets{action: {:chain, :decay, "SkillGemWhirlingBlades", _, _}}, against, params) do
    key = if against == "rotation", do: "extract", else: "other_extract"
    Map.put_new(params, key, "0")
  end

  defp sequence_inputs(_, _, params), do: params

  def inputs(report) do
    for field <- report.fields ++ report.choices,
        into: %{"against" => report.against},
        do: {to_string(field.key), to_string(field.value)}
  end

  defp preferred(%CharacterPlan{direction: %{chain: _, skills: [key]}}), do: key
  defp preferred(%CharacterPlan{direction: %{copy: %{attack: key}}}), do: key

  defp preferred(%CharacterPlan{encounter: %{fight: %{key: {_, [lead | _], :attack, _, _, _}}}}), do: lead

  defp preferred(%WeaponSets{action: {:chain, _, key, _, _}}), do: key
  defp preferred(%WeaponSets{action: {:orbit, _}}), do: "SkillGemWhirlingBlades"
  defp preferred(%WeaponSets{action: {:mirage, key, _}}), do: key
  defp preferred(%WeaponSets{action: {:enable, _, key}}), do: key

  defp preferred(%Routing{target: {:combat, _}} = route) do
    case Target.result(route) do
      %{before: %{inputs: inputs}} -> inputs["attack"] || "idle"
      _ -> nil
    end
  end

  defp preferred(%Routing{target: {key, _}}) when key in [:viper_opening, :viper_limit], do: "SkillGemViperStrike"
  defp preferred(%Routing{trial: %{outcome: key}}) when key in [:stack, :all_hits, :necrotic], do: "SkillGemViperStrike"
  defp preferred(_), do: nil

  defp comparisons(:equipped, ids, set) do
    [@rotation | for(id <- ids, id != set, do: {"#{@sets[set]} and #{@sets[id]}", id})]
  end

  defp comparisons(%CharacterPlan{}, _, _), do: [@rotation]
  defp comparisons(%Routing{trial: %{scenario: :current}}, _, _), do: [@rotation]
  defp comparisons(%WeaponSets{action: {:chain, _, _, _, _}}, _, _), do: [@rotation, @change]
  defp comparisons(%WeaponSets{action: {:orbit, _}}, _, _), do: [@rotation, @change]
  defp comparisons(_, _, _), do: [@change, @rotation]

  defp mode("rotation"), do: :rotation
  defp mode("change"), do: :change
  defp mode(_), do: :sets

  defp assumptions(draft) do
    draft
    |> CharacterPlan.Draft.resources()
    |> Map.take(~w(mana spirit beast_spirit target_armour))
    |> Map.merge(%{
      "resources" => "limited",
      "regen" => to_string(draft.recovery),
      "scenario" => to_string(draft.scenario)
    })
  end

  defp pair(ws, at, set, %CharacterPlan{} = preview, "rotation", params) do
    targets = Map.keys(preview.equipment.ids) -- Map.keys(preview.equipment.copies)
    key = params["attack"] || preferred(preview)
    focus = %{targets: targets, skills: [key]}

    with {:ok, context} <- load(%{ws | viper_level: Progression.rank(ws.level)}, at, set, focus) do
      estimated =
        Map.merge(context, %{
          estimated_rank: true,
          opening_cast: get_in(preview.encounter, [:fight, :setup]),
          project_weapon: is_nil(preview.equipment.copies["main" <> set])
        })

      {:ok, estimated, estimated}
    end
  end

  defp pair(ws, at, set, source, value, _), do: pair(ws, at, set, source, value)

  defp pair(ws, at, set, :equipped, "rotation") do
    with {:ok, context} <- load(ws, at, set), do: {:ok, context, context}
  end

  defp pair(ws, at, set, :equipped, other) do
    with {:ok, a} <- load(ws, at, set), {:ok, b} <- load(ws, at, other), do: {:ok, a, b}
  end

  defp pair(ws, at, set, %WeaponSets{} = proposed, _) do
    if WeaponSets.cross_set?(proposed) do
      {:error, :cross_set}
    else
      Routing.exclusive(fn -> WeaponSets.combat_pair(ws, at, set, proposed) end)
    end
  end

  defp pair(ws, at, set, %Routing{at: at} = proposed, _) do
    with true <- proposed.source == Routing.source(ws),
         base = %{ws | level: proposed.level || ws.level},
         plan = Routing.project(base, proposed, :copy),
         next = %{base | plan: plan},
         next = if(proposed.trial, do: Trial.preview(next, proposed.trial), else: next),
         true <- set in Explore.sets(next, :current),
         {:ok, a} <- load(base, at, set),
         {:ok, b} <- load(next, :current, set) do
      {:ok, a, b}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp pair(_, _, _, _, _), do: {:error, :invalid}

  @doc false
  def load(ws, at, set), do: load(ws, at, set, nil)

  defp load(ws, at, set, focus) do
    with {:ok, input} <- Calculations.prepare_saved(ws, at, set),
         {:ok, %{"gems" => gems}} <- Gems.fetch(input.scaling_revision) do
      rows = Explore.snapshot(ws, at)["skills"] || []
      opts = [squire: ws.squire_skill]
      report = Calculations.evaluate(input)
      context = Context.build(input, report, rows, gems, opts)

      # A linked or companion sequence has no preferred player attack.
      # Project the same default the comparison will put in its selector.
      focus =
        case focus do
          %{skills: [nil]} ->
            case Attack.options(context, nil) do
              [{_, key} | _] -> %{focus | skills: [key]}
              [] -> nil
            end

          _ ->
            focus
        end

      {context, projection} =
        case Calculations.Fight.Projection.prepare(input, report, focus) do
          {_, _, nil} -> {context, nil}
          {projected, estimate, note} -> {Context.build(projected, estimate, rows, gems, opts), note}
        end

      {:ok, label_items(Map.put(context, :projection, projection), ws)}
    else
      _ -> {:error, :unavailable}
    end
  end

  def label_items(context, ws) do
    copies = Explore.Collection.labels(ws.items)

    labels =
      for slot <- Map.keys(context.input.equipment.items),
          label = copies[ws.slots[slot]],
          into: %{},
          do: {slot, label}

    Map.put(context, :labels, labels)
  end
end
