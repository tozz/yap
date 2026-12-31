defmodule YapWeb.ExploreLive.CombatPanel do
  use YapWeb, :live_component
  alias Yap.Explore
  alias Yap.Explore.{CharacterPlan, Combat, CombatProfile, Routing, WeaponSets}
  alias YapWeb.ExploreLive.{DamageSources, Experiment}
  import Yap.Calculations.Interactions.Context, only: [number: 1]
  embed_templates "combat_panel/*"

  @max_fields 2 * Yap.Calculations.Combat.Settings.max_fields()
  @sides for {left, right} <- [attack: :other] ++ Yap.Calculations.Combat.Settings.observations(),
             do: {to_string(left), to_string(right)}
  @left_party for {key, _} <- Yap.Calculations.Combat.Roster.sides(), do: to_string(key)
  @right_party for {_, key} <- Yap.Calculations.Combat.Roster.sides(), do: to_string(key)
  @left_fields Enum.map(@sides, &elem(&1, 0))
  @right_fields ["other_ms" | Enum.map(@sides, &elem(&1, 1))]

  @sections [
    play: "Timing and hits",
    blades: "Blade Vortex",
    enemy: "Enemy defences",
    resources: "Resource costs",
    defence: "Incoming hits and recovery",
    formation: "Companion and minion attacks",
    allies: "Ally observations"
  ]

  @impl true
  def update(%{source: source} = assigns, %{assigns: %{source: source}} = socket) do
    {:ok, assign(socket, assigns)}
  end

  def update(assigns, socket) do
    inline = match?({_, _, _, :equipped}, assigns.source)
    {profile, inputs} = profile(assigns.source)

    socket =
      socket
      |> cancel()
      |> assign(assigns)
      |> assign(
        inline: inline,
        profile: profile,
        open: inline,
        report: nil,
        missing_set: nil,
        eligibility: assigns[:eligibility],
        error: nil,
        dirty: false,
        pending: %{},
        observations: %{},
        focus: false,
        origin: origin(assigns.source),
        gem_revision: gem_revision(assigns.source),
        job: nil,
        sections: @sections,
        nonce: Ecto.UUID.generate()
      )

    {:ok, if(inline, do: run(socket, inputs), else: socket)}
  end

  defp profile({ws, at, set, :equipped}) do
    case CombatProfile.fetch(ws, at, set) do
      {:ok, params} -> {{:saved, params}, params}
      tag -> {tag, %{}}
    end
  end

  defp profile(_), do: {:none, %{}}

  defp gem_revision(%CharacterPlan{draft: draft}), do: draft.gem_revision
  defp gem_revision({ws, _, _, _}), do: GameTips.revision(ws)

  defp origin(%CharacterPlan{direction: direction}), do: "Generated direction · #{direction.title}"
  defp origin({_, _, _, %WeaponSets{title: title}}), do: title
  defp origin({_, _, _, %Routing{trial: %{scenario: :improve}}}), do: "Proposed tree and equipment"
  defp origin({_, _, _, %Routing{trial: %{scenario: arm}}}), do: Experiment.title(arm)
  defp origin({_, _, _, %Routing{}}), do: "Proposed route"
  defp origin(_), do: "Equipped items and active skills"

  @impl true
  def handle_event("open", _, %{assigns: %{inline: false, open: false}} = socket) do
    socket = assign(socket, open: true)
    {:noreply, run(assign(socket, focus: false), current(socket.assigns.report))}
  end

  def handle_event("dismiss", _, %{assigns: %{inline: false}} = socket) do
    {:noreply, socket |> cancel() |> assign(open: false, dirty: false, pending: %{}, error: nil)}
  end

  def handle_event("cancel", _, socket), do: {:noreply, cancel(socket)}

  def handle_event("reset", _, %{assigns: %{open: true}} = socket) do
    {:noreply, run(assign(socket, focus: true), :reset)}
  end

  def handle_event(
        "edited",
        %{"nonce" => nonce, "combat" => params},
        %{assigns: %{open: true, job: nil, report: %{} = report, nonce: nonce}} = socket
      )
      when is_map(params) and map_size(params) <= @max_fields do
    fields = current(report)

    pending =
      for {key, value} <- params,
          Map.has_key?(fields, key),
          is_binary(value),
          byte_size(value) <= 128,
          value != fields[key],
          into: %{},
          do: {key, value}

    {:noreply, assign(socket, pending: pending, dirty: pending != %{})}
  end

  def handle_event(
        "compare",
        %{"nonce" => nonce, "combat" => params} = event,
        %{assigns: %{open: true, job: nil, report: %{} = report, nonce: nonce}} = socket
      )
      when is_map(params) and map_size(params) <= @max_fields do
    before = current(report)

    # A sole attack has no visible selector. Carry its identity with the
    # observations when the proposed attack moves between columns.
    right = if report.left.skill, do: @right_fields, else: ["attack_ms" | @right_fields]

    params =
      before
      |> Map.take(~w(attack other))
      |> Map.merge(Map.take(params, Map.keys(before)))
      |> clear_observations(
        before,
        "attack",
        ["attack_ms" | @left_fields] -- (@left_party ++ ~w(attack reserved ally vortex placement placement_mode))
      )
      |> clear_observations(
        before,
        "other",
        right -- (@right_party ++ ~w(other other_reserved other_ally other_vortex other_placement other_placement_mode))
      )
      |> change_mode(socket.assigns)
      |> comparison_goal(socket.assigns)

    params =
      if event["action"] == "recommend" and Map.get(params, "against", report.against) == "rotation" do
        Map.put(params, "recommend", "true")
      else
        params
      end

    {:noreply, run(assign(socket, focus: true), params)}
  end

  def handle_event(
        "timing",
        %{"nonce" => nonce, "scenario" => scenario},
        %{assigns: %{open: true, job: nil, dirty: false, nonce: nonce, report: %{recommendations: rows} = report}} =
          socket
      )
      when is_list(rows) do
    case Enum.find(rows, &(&1.scenario == scenario)) do
      %{preview: %{params: changes}} ->
        {:noreply, run(assign(socket, focus: true), Map.merge(current(report), changes))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(
        event,
        %{"nonce" => nonce},
        %{
          assigns: %{
            source: {ws, at, set, :equipped},
            job: nil,
            nonce: nonce,
            dirty: false,
            report: %{mode: :rotation} = report
          }
        } = socket
      )
      when event in ["save", "forget"] do
    params = if event == "forget", do: :forget, else: current(report)

    case Explore.save_combat(socket.assigns.current_scope, ws, at, set, params) do
      {:ok, updated} ->
        send(self(), {:goals_saved, updated.goals, :combat})
        source = {updated, at, set, :equipped}
        {profile, _} = profile(source)

        {:noreply,
         assign(socket, source: source, profile: profile, error: nil, nonce: Ecto.UUID.generate(), focus: false)}

      {:error, :stale} ->
        {:noreply, finish(socket, {:error, :stale})}

      _ ->
        {:noreply, profile_error(socket)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, profile_error(socket)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp profile_error(socket), do: assign(socket, error: "Could not update your saved assumptions. Try again.")

  defp profile_label(:none, _), do: "Private to this build, stage and weapon set."
  defp profile_label(:changed, _), do: "This setup changed. Check your measurements before saving again."

  defp profile_label({:saved, inputs}, report) do
    if current(report) == inputs,
      do: "Saved for this build, stage and weapon set. Choose Saved combat goal in Improve or Routes.",
      else: "Saved assumptions differ from this comparison."
  end

  defp ally_notes(%{output: %{allies: observations, breakdown: %{formation: %{budget: budget}}}}) do
    Enum.filter(observations, &(&1.triggers != nil or (is_number(&1.total) and not budget.blocked)))
  end

  defp ally_notes(side), do: side.output.allies

  # Discard an old observation when its skill changes, but respect a new
  # measurement supplied in the same submission.
  defp clear_observations(inputs, before, key, fields) do
    if inputs[key] in [nil, before[key]] do
      inputs
    else
      Map.reject(inputs, fn {name, value} -> name in fields and value == before[name] end)
    end
  end

  # Only reuse a measurement for the same setup. On the Combat tab the
  # equipped set stays on the left and each right set has its own inputs.
  defp change_mode(%{"against" => next} = inputs, %{report: %{against: next}}), do: inputs

  defp change_mode(%{"against" => next} = inputs, %{inline: true, observations: saved, report: report}) do
    # A set without a player attack hides the timing controls in rotation.
    # Restore them with the attack, while keeping any shared fields on screen.
    left = if report.left.skill, do: ["attack_ms" | @left_fields], else: @left_fields
    prior = Map.drop(saved[next] || %{}, left)
    right = if report.left.skill, do: @right_fields, else: ["attack_ms" | @right_fields]
    Map.merge(prior, Map.drop(inputs, right))
  end

  # In a proposal dialog the proposed attack moves between columns.
  defp change_mode(%{"against" => next} = inputs, %{inline: false, observations: saved, report: report}) do
    sides = @left_fields ++ @right_fields
    # A cleared time must stay cleared when a different attack moves
    # into the same field. Restore the current side separately below.
    base = Map.merge(Map.drop(saved[next] || %{}, ["attack_ms" | sides]), Map.drop(inputs, sides))

    base =
      case {next, saved[next]} do
        {"rotation", _} ->
          case inputs["other_ms"] do
            nil when not is_nil(report.left.skill) -> Map.delete(base, "attack_ms")
            ms when ms in [nil, "", "0"] -> base
            ms -> Map.put(base, "attack_ms", ms)
          end

        {"change", previous} ->
          # Rotation starts on the proposal. Restore the current attack's
          # own time even if the previous proposal was unavailable. The
          # comparison owns the fallback when only the right side can act.
          prior = previous || %{}
          restored = Map.merge(Map.delete(base, "attack_ms"), Map.take(prior, ["attack_ms" | @left_fields]))

          if inputs["attack_ms"] && (prior["other_ms"] != "0" or inputs["attack_ms"] != restored["attack_ms"]) do
            Map.put(restored, "other_ms", inputs["attack_ms"])
          else
            restored
          end

        _ ->
          base
      end

    # Rotation compares both strategies itself and has no strategy
    # selector. Restore the choice only for the same proposed attack.
    skill = inputs["attack"]

    base =
      case {next, saved[next]} do
        {"change", %{"other" => ^skill, "other_strategy" => previous}} ->
          Map.put(base, "other_strategy", previous)

        _ ->
          base
      end

    for {shared, right} <- @sides, reduce: base do
      acc ->
        {from, to} = if next == "rotation", do: {right, shared}, else: {shared, right}
        if inputs[from], do: Map.put(acc, to, inputs[from]), else: acc
    end
  end

  defp change_mode(inputs, _), do: inputs

  # The destination roster determines which goals are available. An
  # ally may belong to just one set, or cost no Spirit at all.
  defp comparison_goal(%{"against" => next, "goal" => "combined"} = inputs, %{report: report, observations: saved})
       when next != report.against do
    Map.put(inputs, "goal", {:prefer, "combined", get_in(saved, [next, "goal"]) || "sustain"})
  end

  defp comparison_goal(inputs, _), do: inputs

  defp current(nil), do: %{}

  defp current(report), do: Combat.inputs(report)

  # With no current attack the only time field belongs to the proposal.
  # Its value travels with the active skill, never with the empty side.
  defp retained_inputs(%{against: "change", left: %{skill: nil}} = report), do: Map.delete(current(report), "attack_ms")
  defp retained_inputs(report), do: current(report)

  defp cancel(socket) do
    case socket.assigns[:job] do
      nil -> socket
      job -> socket |> cancel_async(job) |> assign(job: nil)
    end
  end

  defp run(socket, params) do
    %{current_scope: scope, source: source} = socket.assigns
    set = socket.assigns[:weapon_set] || "1"
    socket = socket |> cancel() |> assign(error: nil, resetting: params == :reset)
    params = if params == :reset, do: %{}, else: params

    if params["recommend"] == "true" or match?({_, _, _, %WeaponSets{}}, source) do
      job = {:combat, make_ref()}
      socket |> assign(job: job) |> start_async(job, fn -> evaluate(scope, source, params, set) end)
    else
      finish(socket, evaluate(scope, source, params, set))
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> finish(socket, {:error, :database})
  end

  defp evaluate(scope, %CharacterPlan{} = preview, params, set), do: CharacterPlan.combat(scope, preview, params, set)
  defp evaluate(scope, {ws, at, set, subject}, params, _), do: Explore.combat(scope, ws, at, set, subject, params)

  @impl true
  def handle_async(job, {:ok, result}, %{assigns: %{job: job}} = socket),
    do: {:noreply, finish(socket, result)}

  def handle_async(job, {:exit, _}, %{assigns: %{job: job}} = socket),
    do: {:noreply, finish(socket, {:error, :database})}

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp finish(socket, {:ok, report}) do
    observations = if socket.assigns.resetting, do: %{}, else: socket.assigns.observations
    sides = [report.left, report.right]
    breakdowns = Enum.map(sides, & &1.output.breakdown)
    skills = Enum.flat_map(sides, &[&1.skill | &1.links])

    assign(socket,
      job: nil,
      report: report,
      observations: Map.put(observations, report.against, retained_inputs(report)),
      missing_set: missing_set(socket.assigns.source, report),
      dirty: false,
      pending: %{},
      fields: Enum.group_by(report.fields, & &1.group),
      sides: sides,
      source_tips: DamageSources.references(socket.assigns.gem_revision, breakdowns, skills),
      shared_issues: Enum.filter(report.left.issues, &(&1 in report.right.issues)),
      nonce: Ecto.UUID.generate(),
      rows: rows(report)
    )
  end

  defp finish(socket, {:error, :stale}) do
    if not match?(%CharacterPlan{}, socket.assigns.source), do: send(self(), :stale_equipment)
    assign(socket, job: nil, report: nil, error: "The build or inventory changed. Reload or generate a new preview.")
  end

  defp finish(socket, {:error, reason}) do
    message =
      case reason do
        {:field, label} -> "Check #{label} and compare again."
        :busy -> "Another search is running. Try again when it finishes."
        :unmatched -> "Resolve unmatched item rules in Equipment first."
        :life_reserved -> "The selected passives reserve all available Life. Review Life reservation before comparing."
        :unavailable -> "This comparison is unavailable. Check that the selected set exists in both setups."
        _ -> "Could not compare these setups. Check the values and try again."
      end

    assign(socket, job: nil, error: message)
  end

  defp missing_set({_, _, set, :equipped}, %{left: %{skill: nil}}), do: set
  defp missing_set({_, _, _, :equipped}, %{mode: :sets, right: %{skill: nil}, against: set}), do: set
  defp missing_set(_, _), do: nil

  defp rows(report) do
    sides = [report.left, report.right]

    order =
      Enum.sort_by(measurements(), fn {_, rows} ->
        not Enum.any?(rows, fn {key, _, _} -> to_string(key) == report.goal end)
      end)

    for {heading, measurements} <- order do
      rows =
        for {key, label, measure} <- measurements,
            cells = Enum.map(sides, measure),
            Enum.any?(cells, &(!is_nil(&1))),
            do: {key, label, cells}

      {heading, rows}
    end
  end

  defp measurements do
    [
      {"Player and allies",
       [{:combined, "Combined damage/s", &get_in(Yap.Calculations.Combat.Allies.combined(&1), [:sustain])}]},
      {"Player damage",
       [
         {:opening, "First 3 seconds", & &1.output.opening},
         {:sustain, "Damage/s over 30 s", & &1.output.sustain},
         {:total, "30 s total", & &1.output.total},
         {:direct, "Direct hits", & &1.output.direct},
         {:blade_damage, "Blade Vortex damage", & &1.output.blade_damage},
         {:burst, "Wrath explosions", &if(&1.mechanic == :decay, do: &1.output.detonated)},
         {:vortex, "Copied hits", &if(&1.output.setup > 0, do: &1.output.copied)},
         {:virulent, "Virulent Burst hits", & &1.output.virulent},
         {:ordinary, "Ordinary poison", & &1.output.ordinary}
       ]},
      {"Timing",
       [
         {:simple, "Actions", &if(&1.skill, do: &1.output.actions)},
         {:attacks, "Attacks", &if(&1.skill, do: &1.output.attacks)},
         {:charges, "Power Charges gained", &if(&1.mechanic == :thunder, do: &1.output.charges)},
         {:charged, "Charged slams", &if(&1.mechanic == :thunder, do: &1.output.charged)},
         {:first_charged, "First charged hit", &time(&1.output.first_charged)},
         {:first, "First attack lands", &time(&1.output.first_attack)},
         {:wrath, "First explosion", &time(&1.output.first_burst)},
         {:peak_decay, "Peak Decay", & &1.output.peak_decay},
         {:extractions, "Impales extracted", &if(&1.output.extractions > 0, do: &1.output.extractions)},
         {:blade_contacts, "Blade Vortex hits", &if(&1.output.extractions > 0, do: &1.output.blade_contacts)},
         {:detonations, "Explosions", &if(&1.mechanic == :decay, do: &1.output.bursts)},
         {:placement, "Vortices placed", &if(&1.output.setup > 0, do: &1.output.setup)},
         {:caught, "Shots intercepted", &if(&1.output.setup > 0, do: &1.output.interceptions)},
         {:copies, "Copies connecting", &if(&1.output.setup > 0, do: &1.output.copies)},
         {:first_copy, "First copied hit", &time(&1.output.first_copy)},
         {:contacts, "Main attack hits", &if(&1.skill, do: &1.output.contacts)},
         {:poison, "Peak poisons", &peak(&1.output.poison)},
         {:uptime, "Time poisoned", &time(&1.output.poison[:uptime_ms])},
         {:capped, "Time to poison limit", &time(&1.output.poison[:capped])},
         {:blocked, "Poisons blocked", & &1.output.poison[:blocked]},
         {:expected, "Expected Necrotic applications", &if(&1.output.poison[:lethal], do: &1.output.poison.expected)},
         {:spirit, "Known Spirit cost", &if(&1.skill || &1.reservations > 0, do: &1.reservations)},
         {:flurry_cost, "Tempest Flurry per use", & &1.flurry_cost},
         {:siphon_cost, "Siphoning Strike per use", & &1.siphon_cost},
         {:attack_cost, "Main attack per use", & &1.cost},
         {:other_cost, "Cost per vortex", & &1.setup},
         {:mana_cost, "Mana needed", &if(&1.skill, do: &1.timeline.cost.mana)},
         {:life_cost, "Life needed",
          &if(&1.timeline.cost.life && &1.timeline.cost.life > 0, do: &1.timeline.cost.life)},
         {:recharge, "Cooldown wait", &positive_time(&1.timeline.cooldown_wait)},
         {:pause, "Time between stabs", &positive_time(&1.timeline.pause)},
         {:cost_wait, "Resource wait", &positive_time(&1.timeline.cost_wait)}
       ]},
      {"Survival",
       [
         {:survival, "Maximum raw hit", & &1.defence.max_hit},
         {:taken, "After mitigation", & &1.defence.taken},
         {:split, "Hit taken as", &split(&1.defence)},
         {:resist, "Resistance applied", &resistance(&1.defence)},
         {:remaining, "Hits survived", & &1.defence.survived},
         {:time, "First lethal hit", &if(&1.defence.lethal, do: time(&1.defence.lethal), else: "Survives 30 s")},
         {:avoidance, "Chance to evade", &"#{&1.defence.avoided}%"},
         {:life, "Available Life", & &1.defence.life},
         {:reserved, "Reserved Life", &if(&1.defence.reserved > 0, do: &1.defence.reserved)},
         {:shield, "Energy Shield", & &1.defence.shield},
         {:armour, "Armour", & &1.defence.armour},
         {:effective, "Rating used for reduction", &effective(&1.defence)},
         {:evasion, "Evasion", & &1.defence.evasion},
         {:remaining_life, "Life at the end", & &1.defence.life_left},
         {:life_gain, "Life recovered", & &1.defence.healed},
         {:energy_gain, "Shield recharged", & &1.defence.recharge},
         {:ghost, "Ghost Dance recovery", &if(&1.defence.ghost_active, do: &1.defence.ghost)},
         {:diverted, "Taken from Mana", &if(&1.defence.mana_defence, do: &1.defence.diverted)},
         {:failure, "First missed payment", &time(&1.defence.warning)}
       ]}
    ]
  end

  defp split(%{split: [_]}), do: nil
  defp split(d), do: Enum.map_join(d.split, " · ", fn {type, share} -> "#{number(share * 100)}% #{type}" end)
  defp resistance(%{resistances: map}) when map_size(map) == 0, do: nil
  defp resistance(d), do: Enum.map_join(Enum.sort(d.resistances), " · ", fn {type, n} -> "#{n}% #{type}" end)

  defp effective(d) do
    if Enum.any?(d.effective, fn
         {"physical", n} -> n != d.armour
         {_, n} -> n > 0
       end) do
      Enum.map_join(Enum.sort(d.effective), " · ", fn {type, n} -> "#{number(n)} #{type}" end)
    end
  end

  defp time(nil), do: nil
  defp time(ms), do: "#{number(ms / 1000)} s"
  defp positive_time(ms) when ms > 0, do: time(ms)
  defp positive_time(_), do: nil
  defp peak(nil), do: nil
  defp peak(poison), do: "#{poison.peak} / #{poison.limit}"
  defp display(:immune), do: "Immune"
  defp display(nil), do: "—"
  defp display(value) when is_number(value), do: number(value)
  defp display(value), do: value

  defp metric(x, "survival"), do: "#{x.incoming} hits survived"
  defp metric(%{combined: nil}, "combined"), do: "unmeasured"
  defp metric(x, "combined"), do: "#{number(x.combined)} combined damage/s"
  defp metric(%{measured: false}, _), do: "unmeasured"
  defp metric(x, "opening"), do: "#{number(x.opening)} damage in 3 s"
  defp metric(x, "simple"), do: "#{x.actions} actions · #{number(x.sustain)} damage/s"
  defp metric(x, _), do: "#{number(x.sustain)} damage/s"

  defp speed(%{issue: :late}, _), do: "misses the setup window"
  defp speed(%{issue: :unavailable}, _), do: "unverified"

  defp speed(%{delta: delta}, goal) do
    unit = if goal == "opening", do: "damage in 3 s", else: "damage/s"
    sign = if delta > 0, do: "+", else: ""
    "#{sign}#{number(delta)} #{unit}"
  end

  defp rotation(assigns) do
    ~H"""
    <article id={"#{@id}-#{@row.scenario}"}>
      <div class="status">
        <strong>{if @row.scenario == "boss", do: "Lone boss", else: "Fresh packs"}</strong>
        <span>{@row.tried} tried</span>
      </div>
      <%= if @row.best do %>
        <p class="choice">{GameTips.inline(@row.best.title, @references)}</p>
        <p>{metric(@row.best, @goal)}</p>
        <p :if={@row.best != @row.baseline} class="muted">
          {GameTips.inline(@row.baseline.title, @references)} · {metric(@row.baseline, @goal)}
        </p>
        <p :if={@row.best.wait > 0}>Wait for resources · {time(@row.best.wait)}</p>
        <p :if={@row.best.interruption} class="caution">Under pressure, interrupted at {time(@row.best.interruption)}.</p>
      <% else %>
        <p class="choice">No verified winner</p>
      <% end %>
      <p :if={@row.note}>{@row.note}</p>
      <%= if @row.preview do %>
        <p :if={!@row.best || @row.best == @row.baseline} class="muted">
          Alternative · {GameTips.inline(@row.preview.title, @references)}{if @row.preview.measured,
            do: " · #{metric(@row.preview, @goal)}"}
        </p>
        <p :if={@row.preview.burst}>
          First burst at {time(@row.preview.burst)} · {@row.preview.bursts} explosions
        </p>
        <p :if={@row.preview.peak}>Peak Decay · {display(@row.preview.peak)}</p>
        <p :if={@row.preview.blades > 0}>{@row.preview.blades} {GameTips.inline("Blade Vortex", @references)} hits</p>
      <% end %>
      <p :if={@row.threshold} class="muted">{@row.threshold}</p>
      <details :if={@row.speed != []} class="speed">
        <summary>What if my attack speed changes?</summary>
        <p>Same sequence compared with {GameTips.inline(@row.baseline.title, @references)}.</p>
        <p :for={trial <- @row.speed}>{trial.ms} ms · {speed(trial, @goal)}</p>
      </details>
      <button
        :if={@row.preview}
        id={"#{@id}-use-#{@row.scenario}"}
        class="btn sm soft"
        type="button"
        phx-click="timing"
        phx-value-nonce={@nonce}
        phx-value-scenario={@row.scenario}
        phx-target={@target}
        disabled={@busy}
      >
        {if !@row.best || @row.best == @row.baseline, do: "Compare alternative", else: "Use timing"}
      </button>
    </article>
    """
  end

  defp height(amount, sides) do
    largest =
      for s <- sides, n <- s.output.buckets || [], reduce: 1 do
        best -> max(best, n)
      end

    Float.round(100 * amount / largest, 2)
  end

  defp assumption(assigns) do
    ~H"""
    <%= if @field.options do %>
      <.input
        type="select"
        name={"combat[#{@field.key}]"}
        id={"#{@id}-#{@field.key}"}
        label={@field.label}
        options={@field.options}
        value={@pending[to_string(@field.key)] || @field.value}
      />
    <% else %>
      <.input
        type="number"
        name={"combat[#{@field.key}]"}
        id={"#{@id}-#{@field.key}"}
        label={@field.label}
        value={@pending[to_string(@field.key)] || @field.value}
        min={@field.min}
        max={@field.max}
        step="1"
        required={
          not is_nil(@field.value) and
            @field.key not in [:other_ms, :hit_left, :hit_right, :ally, :other_ally, :clone, :other_clone]
        }
        description={@field.help}
      />
    <% end %>
    """
  end

  defp label(:attack, :rotation), do: "Player attack"
  defp label(:attack, _), do: "Left attack"
  defp label(:other, _), do: "Right attack"
end
