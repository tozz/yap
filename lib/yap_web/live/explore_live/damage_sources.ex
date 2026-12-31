defmodule YapWeb.ExploreLive.DamageSources do
  use YapWeb, :html
  import Yap.Calculations.Interactions.Context, only: [number: 1]

  attr :data, :map, required: true
  attr :id, :string, required: true
  attr :label, :string, default: "Damage by source"
  attr :references, :map, required: true
  attr :poison, :map, default: nil

  def report(assigns) do
    assigns =
      assigns
      |> assign(:group, assigns.data.formation)
      |> assign(:projected, projected?(assigns.data))
      |> assign(:total, assigns.data.total)

    ~H"""
    <details class="damage-sources" id={@id} phx-mounted={JS.ignore_attributes("open")}>
      <summary>
        {GameTips.inline(@label, @references)}
        <span :if={@total}> · {number(@total.sustain)}/s {if @projected, do: "projected "}subtotal</span>
        <span :if={!@total && @group && @group.budget.blocked}> · check reservations</span>
        <span :if={!@total && @group && !@group.budget.blocked}> · enter ally hits</span>
      </summary>
      <p :if={@group && @group.budget.issue} class="limit">{GameTips.inline(@group.budget.issue, @references)}</p>
      <p :if={@group && @group.budget.entries != []}>
        {if @group.budget.unknown != [], do: "At least "}{@group.budget.spent} of {@group.budget.allowance} Spirit. {GameTips.inline(
          prices(@group.budget.entries),
          @references
        )}
      </p>
      <p :if={@data.override && !@group[:budget][:blocked]}>
        The observed party rate replaces individual ally estimates.
      </p>
      <table :if={@total} aria-label={@label}>
        <thead>
          <tr>
            <th scope="col">Source</th><th scope="col">First 3 s</th><th scope="col">30 s</th><th scope="col">Avg/s</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @data.rows} data-source={row.key}>
            <th scope="row">{GameTips.inline(row.name, @references)}</th>
            <td>{number(row.opening)}</td><td>{number(row.total)}</td><td>{number(row.sustain)}</td>
          </tr>
        </tbody>
        <tfoot :if={length(@data.rows) > 1}>
          <tr>
            <th scope="row">Subtotal</th><td>{number(@total.opening)}</td><td>{number(@total.total)}</td><td>
              {number(@total.sustain)}
            </td>
          </tr>
        </tfoot>
      </table>
      <p :if={@poison}>
        Poison active for {number(@poison.uptime_ms / 1000)} s · peak {@poison.peak}/{@poison.limit}.
        <span :if={@poison.capped}>First reached the limit at {number(@poison.capped / 1000)} s.</span>
        <span :if={@poison.triggered > 0}>
          {GameTips.inline("Virulent Burst", @references)} {ngettext(
            "triggered once",
            "triggered %{count} times",
            @poison.triggered
          )} and contributed {number(@poison.burst_poison)} ordinary poison damage.
        </span>
        <span :if={@poison.lethal}>Necrotic damage is excluded.</span>
      </p>
      <%= if @group && !@data.override && !@group.budget.blocked do %>
        <p :if={@group.mark_issue} class="limit">{GameTips.inline(@group.mark_issue, @references)} Mark bonus excluded.</p>
        <p :if={@group.marked > 0}>
          Targets already Marked for {number(@group.marked / 1000)} s. Casting and refreshing the Mark are outside this rotation.
        </p>
        <p :if={@group.breaks}>
          {GameTips.inline("Armour Breaker", @references)} reduces armour for later hits on the same enemy.
        </p>
        <p :if={@projected}>
          Projected companion bonus from the target weapon, with minimum local rolls and no quality.
        </p>
        <p :for={actor <- @group.actors} data-actor={actor.id}>
          <strong>
            <%= if actor.id == :squire do %>
              <span data-game-tip={@references[String.replace_prefix(actor.name, "Squire · ", "")]}>{actor.name}</span>
            <% else %>
              {GameTips.inline(actor.name, @references)}
            <% end %>
            × {actor.count}
          </strong>
          <%= if actor.stopped do %>
            {GameTips.inline(actor.stopped, @references)}
          <% else %>
            · {ngettext("1 hit", "%{count} hits", actor.hits)} · {actor.interval} ms per hit.
            <span :if={actor.cold_conversion > 0}>{actor.cold_conversion}% of Physical converted to Cold.</span>
            <span :if={actor.linked > 0}>{ngettext("1 hit", "%{count} hits", actor.linked)} with {GameTips.inline(
              "Holyflame Link",
              @references
            )}.</span>
            <span :if={actor.raw == 0 && actor.source}>Added damage only.</span>
            <span :if={actor.raw == 0 && !actor.source}>Enter a base hit to include this attack.</span>
            <span :if={actor.weapon == :missing}>The main-hand transfer needs weapon damage.</span>
            <span :if={actor.heft != 1}>{GameTips.inline("Heft", @references)} applies to the weapon range only.</span>
            <span :if={actor.excluded != []}>Check other effects of {GameTips.inline(
              Enum.join(actor.excluded, ", "),
              @references
            )}.</span>
          <% end %>
        </p>
        <p>
          Use average Physical damage per connected attack before bonuses and armour. Enter base timing before speed bonuses.
          Count only seconds in range.
          <span :if={Enum.any?(@group.actors, &(&1.id == :rhoa))}>The Rhoa attacks while dismounted.</span>
          <span :if={Enum.any?(@group.actors, &(&1.id == :squire))}>Check the Squire’s own weapon and attack.</span>
        </p>
      <% end %>
      <p :if={@total}>Only the sources shown contribute. The average includes downtime over 30 seconds.</p>
    </details>
    """
  end

  defp projected?(%{override: false, formation: %{actors: actors}}),
    do: Enum.any?(actors, &(&1.weapon in [:minimum, :plain]))

  defp projected?(_), do: false

  # Use one revision for both sides, including granted skills which
  # don't appear in the list of socketed gems.
  def references(revision, breakdowns, skills \\ []) do
    actors = for data <- breakdowns, actor <- get_in(data, [:formation, :actors]) || [], do: actor
    names = Enum.flat_map(actors, &[String.replace_prefix(&1.name, "Squire · ", "") | &1.excluded])
    reserved = for data <- breakdowns, entry <- get_in(data, [:formation, :budget, :entries]) || [], do: entry.name

    related = [
      "Blade Vortex",
      "Wolf Pack",
      "Tame Beast",
      "Rhoa Mount",
      "Armour Breaker",
      "Heft",
      "Falling Thunder",
      "Tempest Flurry",
      "Siphoning Strike"
    ]

    tips =
      for name <- Enum.uniq(names ++ related ++ reserved ++ skills),
          tip = GameTips.gem(revision, name),
          into: %{},
          do: {name, tip}

    tips
    |> GameTips.with_grant(revision, "Dreamer’s Wrath", nil)
    |> GameTips.with_grant(revision, "Virulent Burst", nil)
    |> GameTips.with_grant(revision, "Blazing Vortex", "Bow")
    |> GameTips.with_grant(revision, "Holyflame Link", nil)
    |> GameTips.with_grant(revision, "Summon Azmerian Wolf", nil)
    |> GameTips.with_grant(revision, "Doom Blast", nil)
  end

  defp prices(entries) do
    Enum.map_join(entries, " · ", fn e ->
      if e.cost > 0, do: "#{e.name} #{e.cost}", else: "#{e.name} unknown"
    end)
  end
end
