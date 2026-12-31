defmodule YapWeb.ExploreLive.FightReport do
  use YapWeb, :html

  alias Yap.Calculations.Fight
  alias Yap.Calculations.Fight.Delivery
  alias YapWeb.ExploreLive.DamageSources
  alias Yap.Calculations.Interactions.{Context, Resources}

  attr :fight, :map, required: true
  attr :references, :map, required: true
  attr :revision, :string, required: true

  def report(assigns) do
    fight = assigns.fight
    tips = DamageSources.references(assigns.revision, [fight.normal[:breakdown], fight.conservative[:breakdown]])

    assigns =
      assign(assigns,
        references: Map.merge(tips, assigns.references),
        timing_only: fight.metric == :attack and not is_number(fight.normal[:damage])
      )

    ~H"""
    <section class="replay" id="fight-replay" aria-labelledby="fight-heading" aria-live="polite">
      <h3 id="fight-heading">{GameTips.inline(@fight.label, @references)} · 30 seconds</h3>
      <dl>
        <%= for {id, label, run} <- [{"normal", "With these assumptions", @fight.normal}, {"stress", @fight.stress, @fight.conservative}] do %>
          <div id={"fight-#{id}"}>
            <dt>{GameTips.inline(label, @references)}</dt>
            <dd>
              <strong>{GameTips.inline(outcome(@fight.metric, run), @references)}</strong>
              <span :if={run.first_ms}>{first(@fight.metric)} {seconds(run.first_ms)}</span>
              <span :if={run[:toads] != nil}>{GameTips.inline(count(run.toads, "possible Witchtoad spawn"), @references)}</span>
              <span :if={run[:physical] && run.count > 0}>
                {elem(run.physical, 0)}–{elem(run.physical, 1)} Physical before armour
              </span>
              <span :if={run[:per_hit] && run.per_hit > 0}>+{run.per_hit} Fire per ally hit from your Life</span>
              <span :if={@fight.metric == :linked && run[:attacks] != nil}>
                {count(run.attacks, "player attack")}
              </span>
              <span :if={is_number(run[:damage])}>
                {if run[:basis] == :base, do: "Projected · "} First 3 s · {Context.number(run.opening_damage)} player damage.
                Average · {Context.number(run.sustained)}/s
              </span>
              <span :if={run.stopped} class="limit">{GameTips.inline(run.stopped, @references)}</span>
            </dd>
          </div>
        <% end %>
      </dl>
      <DamageSources.report
        :for={
          {id, label, run} <- [
            {"normal", "Damage by source", @fight.normal},
            {"stress", "Under harder conditions", @fight.conservative}
          ]
        }
        :if={run[:breakdown] && (id == "normal" || run.breakdown != @fight.normal[:breakdown])}
        data={run.breakdown}
        id={"fight-sources-#{id}"}
        label={label}
        references={@references}
        poison={run[:poison]}
      />
      <p :if={@fight.other} id="fight-other">
        {scenario(@fight.other)} · {GameTips.inline(summary(@fight.other, :normal), @references)}
      </p>
      <p :if={@fight.setup && @fight.normal.actions > 0}>
        Open with {GameTips.inline(@fight.setup, @references)}. Its cost and cast time are included.
      </p>
      <p>{GameTips.inline(@fight.condition, @references)}</p>
      <p :if={@fight.spirit > 0 && @fight.spirit > @fight.assumptions.spirit}>
        To try a different Spirit budget, change <strong>Available Spirit</strong> under Adjust assumptions.
      </p>
      <p :if={@fight.uncertain || @timing_only || @fight[:unpriced_attack]}>
        <span :if={@fight[:unpriced_attack]}>
          Only ally damage is shown. YAP can’t verify {GameTips.inline(@fight.unpriced_attack, @references)} on this setup.
        </span>
        {if @timing_only, do: "Player damage is unconfirmed. "}
        {if @fight.uncertain, do: "Check the actual reservation costs in game. "} This result does not affect the order of the builds.
      </p>
      <details id="fight-costs" phx-mounted={JS.ignore_attributes("open")}>
        <summary>Time and resources</summary>
        <p>
          <%= cond do %>
            <% @fight.metric == :companions -> %>
              The player gives no commands during the fight.
            <% @fight.assumptions[:weapon_ms] -> %>
              Base weapon interval · {seconds(@fight.assumptions.weapon_ms)} before skill and attack speed modifiers.
            <% @fight.metric == :attack -> %>
              {seconds(@fight.assumptions.action_ms)} per attack before cooldowns and channels.
              <span :if={@fight.mechanic == :vortex}>Allow {seconds(@fight.assumptions.placement)} to place a vortex.</span>
            <% true -> %>
              {seconds(@fight.assumptions.action_ms)} per action before cooldowns and channels.
          <% end %>
          <span :if={@fight.setup}>Opening cast · {seconds(@fight.assumptions[:cast_ms] || @fight.assumptions.action_ms)}.</span>
          <%= if @fight.assumptions[:swap_ms] do %>
            Allow {seconds(@fight.assumptions.swap_ms)} per swap. Both sets share the smaller pools and slower recovery.
          <% end %>
        </p>
        <p>
          Start with {Context.number(@fight.pools.max_life)} Life and {Context.number(@fight.pools.max_mana)} Mana.
          Recover {Context.number(@fight.pools.life_rate)} Life and {Context.number(@fight.pools.mana_rate)} Mana per second.
          <%= if @fight.spirit > 0 do %>
            <%= if @fight[:reservation] do %>
              Known reservations use {@fight.spirit} Spirit. Estimates round each reservation up.
            <% else %>
              Base reservations use {@fight.spirit} Spirit before efficiency and unknown costs.
            <% end %>
            The allowance is {@fight.assumptions.spirit}.
          <% end %>
        </p>
        <p :for={{label, run} <- [{"Your assumptions", @fight.normal}, {"Harder conditions", @fight.conservative}]}>
          <b>{label}</b> · {count(run.actions, "action")} · {Resources.describe(run.spent)} spent. {waiting(run)}
          <span :if={run[:minimum_life] && run.spent.life > 0}>Lowest Life after costs · {run.minimum_life}</span>
        </p>
        <p>
          Incoming damage and healing from pickups are excluded. Changing assumptions only updates this preview.
        </p>
      </details>
    </section>
    """
  end

  def outcome(:eruption, run), do: count(run.count, "possible eruption")
  def outcome(:eclipse, run), do: "#{seconds(run.uptime_ms)} active · #{count(run.count, "volley")}"
  def outcome(:removal, run), do: count(run.count, "possible Doom Blast")
  def outcome(:companions, run), do: count(run.count, "ally hit")
  def outcome(:self_hits, run), do: count(run.count, "possible self-hit")
  def outcome(:linked, run), do: "#{seconds(run.uptime_ms)} linked to the active Squire"
  def outcome(:follow_up, run), do: count(run.count, "possible follow-up")
  def outcome(:rotation, run), do: count(run.count, "paid sequence")
  def outcome(:attack, %{unit: :burst} = run), do: count(run.count, "possible burst")
  def outcome(:attack, %{unit: :charged} = run), do: "#{run.count} charged of #{count(run[:slams] || 0, "slam")}"
  def outcome(:attack, %{unit: :copy, count: 1}), do: "1 possible projectile copy"
  def outcome(:attack, %{unit: :copy} = run), do: "#{run.count} possible projectile copies"
  def outcome(:attack, run), do: count(run.count, "attack")

  defp waiting(%{waits: 0, cooldown_wait: 0}), do: "No delays from recovery or cooldowns."
  defp waiting(%{waits: 0} = run), do: "Waited #{seconds(run.cooldown_wait)} for cooldowns."
  defp waiting(%{cooldown_wait: 0} = run), do: "Waited #{seconds(run.waits)} for recovery."
  defp waiting(run), do: "Waited #{seconds(run.waits)} for recovery and #{seconds(run.cooldown_wait)} for cooldowns."

  defp scenario(%{scenario: :packs}), do: "Packs"
  defp scenario(%{scenario: :boss}), do: "Boss without adds"

  defp summary(fight, mode) do
    run = fight[mode]
    outcome = outcome(fight.metric, run)
    time = if run.first_ms, do: " · first at #{seconds(run.first_ms)}", else: ""

    rate =
      cond do
        subtotal = ally_subtotal(fight.metric, run) -> " · damage subtotal #{subtotal}"
        is_number(run[:damage]) -> " · player #{Context.number(run.sustained)}/s"
        true -> ""
      end

    outcome <> time <> rate
  end

  # Keep the comparison tied to the search, even if the player changes
  # an assumption on just one of the proposed versions afterwards.
  def comparison(encounter) do
    if quality = Fight.quality(encounter) do
      rows =
        for fight <- [encounter.fight, encounter.fight.other],
            {mode, label} <- [normal: scenario(fight), conservative: scenario(fight) <> " under stress"],
            run = fight[mode],
            {item, value} <- measures(fight.metric, run) do
          {label, item, value}
        end

      %{key: elem(quality, 0), rows: rows}
    end
  end

  # Solo play already shows the player rate. Once allies contribute,
  # include the same subtotal that the planner evaluates.
  defp ally_subtotal(metric, run) when metric in [:attack, :companions, :linked] do
    if get_in(run, [:breakdown, :formation, :total]) do
      "#{Context.number(Delivery.subtotal(run).sustain)}/s"
    end
  end

  defp ally_subtotal(_, _), do: nil

  defp measures(metric, run) do
    payoff =
      case metric do
        :eclipse -> count(run.count, "volley")
        :linked -> nil
        _ -> outcome(metric, run)
      end

    [
      {:payoff, payoff},
      {:first, if(run.first_ms, do: "first at #{seconds(run.first_ms)}")},
      {:duration, if(metric in [:eclipse, :linked], do: "#{seconds(run.uptime_ms)} active")},
      {:ally, if(metric == :linked, do: "+#{run[:per_hit] || 0} Fire per ally hit")},
      {:attacks, if(metric == :linked, do: count(run[:attacks] || 0, "player attack"))},
      {:spawns, if(metric == :removal, do: count(run[:toads] || 0, "possible Witchtoad spawn"))},
      {:subtotal, ally_subtotal(metric, run)},
      {:damage, if(is_number(run[:damage]), do: "#{Context.number(run.sustained)}/s")}
    ]
  end

  defp count(1, name), do: "1 " <> name
  defp count(n, name), do: "#{n} #{name}s"

  defp first(:eclipse), do: "First activation at"
  defp first(:linked), do: "Link starts at"
  defp first(:rotation), do: "First sequence ends at"
  defp first(_), do: "First opportunity at"
  defp seconds(ms), do: "#{Context.number(ms / 1000)} s"
end
