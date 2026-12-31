defmodule YapWeb.ExploreLive.Experiment do
  use YapWeb, :html
  alias Yap.Calculations.Mechanics
  import YapWeb.ExploreLive.Results, only: [numeral: 1, slot_name: 1, full_slot_name: 1, item_details: 2]

  def title(:current), do: "Starting tree"
  def title(:direct), do: "Direct swap"
  def title(:with_item), do: "Replan with item"
  def title(:without_item), do: "Replan without"

  def status(%{over?: true}), do: "Over budget"
  def status(%{source: :blocked}), do: "Cannot equip"
  def status(%{source: :incompatible}), do: "Incompatible weapons"
  def status(%{source: :transformed}), do: "Modifiers replaced"
  def status(%{source: :provisional}), do: "Requirements unclear"
  def status(%{source: :absent}), do: "Inactive item"
  def status(%{verdict: verdict}), do: status(verdict)
  def status(%{outcome: :all_hits, status: :missing}), do: "Physical and chaos only"
  def status(%{outcome: :all_hits, status: :allowed}), do: "All hit damage counts"
  def status(%{status: :allowed}), do: "Allowed"
  def status(%{status: :conditional}), do: "Conditional"
  def status(%{status: :missing}), do: "No active source"
  def status(%{status: :blocked}), do: "Blocked"
  def status(%{status: :provisional}), do: "Unverified"

  def sources(%{names: []}), do: nil

  def sources(%{status: :blocked, outcome: :stack, names: names}),
    do: "Extra capacity from #{Enum.join(names, " + ")}"

  def sources(%{status: :blocked, names: names}), do: "Source · #{Enum.join(names, " + ")}"
  def sources(verdict), do: Enum.join(verdict.names, " + ")

  def spirit(%{value: n, status: :provisional}), do: "#{n} provisional Spirit"
  def spirit(%{value: n, status: :partial}), do: "#{n} known Spirit, plus unknown rolls"
  def spirit(%{value: n}) when is_integer(n), do: "#{n} Spirit from known sources"
  def spirit(_), do: "Available Spirit unknown"

  def refunds(1), do: "1 refund"
  def refunds(count), do: "#{count} refunds"

  attr :swaps, :list, required: true
  attr :rules, :map, default: nil

  def substitutions(assigns) do
    ~H"""
    <ul class="item-substitutions">
      <li :for={swap <- @swaps}>
        <span class="gear-art"><img src={swap.summary.icon} alt="" /></span>
        <div>
          <strong>{swap.summary.name}</strong>
          · {full_slot_name(swap.slot)}
          <span :if={swap.entry} class="description">{item_details(swap.summary, swap.entry)}</span>
          <span :if={!swap.entry} class="description">Not owned · reviewed effects only</span>
          <span :if={swap.replaced} class="description">
            Replaces {swap.replaced.item.name}
            <%= if (details = item_details(swap.replaced.item, swap.replaced.entry)) != "" do %>
              · {details}
            <% end %>
          </span>
          <button
            :if={@rules && swap.item not in @rules.required}
            type="button"
            class="btn sm link"
            phx-click="item-rule"
            phx-value-action="exclude"
            phx-value-item={swap.item}
            aria-label={"Exclude #{swap.summary.name}"}
          >Exclude item</button>
        </div>
      </li>
    </ul>
    """
  end

  attr :option, :map, required: true
  attr :set, :string, required: true

  def overview(%{option: %{route: %{trial: %{scenario: :improve}}}} = assigns) do
    ~H"""
    <h2 id="route-title">Suggested changes</h2>
    <p class="hint">
      {refunds(@option.cost)} · Same point spend on every set
    </p>
    <p :if={@option.kind == :upgrade} class="hint">Preview only. This setup needs a unique you don’t own.</p>
    <p :if={@option.kind == :support} class="hint">Socket and item changes apply to a private copy.</p>
    <p :if={@option.kind in [:combined, :equipment]} class="hint">
      Save a private copy to equip these items. Your current build keeps its equipment.
    </p>
    """
  end

  def overview(assigns) do
    assigns = assign(assigns, trial: assigns.option.route.trial, result: assigns.option.verdict)

    ~H"""
    <h2 id="route-title">{title(@trial.scenario)}</h2>
    <div id="trial-outcome" aria-live="polite">
      <p>
        <strong>Set {numeral(@set)} · {status(@option)}</strong>
        <span :if={sources(@result)}> · {sources(@result)}</span>
      </p>
      <p :if={@option.over?} class="warning">This allocation exceeds the comparison’s point allowance.</p>
      <p :if={@option.drop_only} class="hint">Optional SSF drop. Add it to your collection before saving this setup.</p>
      <p :if={match?({:error, _}, @option.availability)} class="warning">
        {YapWeb.ExploreLive.ItemRules.message(elem(@option.availability, 1))}
      </p>
      <p :for={reason <- @result.blockers} class="warning">{reason}</p>
      <p :if={@option.source == :blocked && Mechanics.permits?(@result)} class="hint">
        The other sources still apply independently of this item.
      </p>
      <p :if={@trial.displaced} class="hint">Replaces {@trial.displaced} in {slot_name(@trial.equip.slot)}.</p>
      <p :if={@trial.scenario == :direct && @trial.equip.equipped} class="hint">
        Already equipped. The direct swap leaves this snapshot unchanged.
      </p>
      <p :if={@trial.scenario == :without_item && @trial.equip} class="hint">
        Uses your {@trial.equip.name} in {slot_name(@trial.equip.slot)}
        <span :if={@trial.equip.label not in [nil, ""]}> · {@trial.equip.label}</span>
      </p>
      <p :for={slot <- @trial.empty} class="hint">{slot_name(slot)} is empty in this comparison.</p>
      <p :for={{set, other} <- Enum.sort(@option.sets)} :if={set != @set} class="hint">
        Set {numeral(set)} · {status(other.verdict)}
        <span :if={sources(other.verdict)}> · {sources(other.verdict)}</span>
      </p>
      <p :if={@trial.outcome in [:two, :three]} class="hint">
        {spirit(@result.resources.spirit)}. Final reservation costs are unverified.
      </p>
      <p :for={line <- @result.notes} class="hint">{line}</p>
    </div>
    """
  end

  attr :link, :map, required: true
  attr :revision, :string, required: true

  def socket_changes(assigns) do
    ~H"""
    <strong data-game-tip={GameTips.gem(@revision, @link.skill)}>{@link.attack}</strong>
    · every set using this skill.
    <span :for={old <- @link.removed}>
      Unlink <strong data-game-tip={GameTips.gem(@revision, old.id)}>{old.name}</strong>.
    </span>
    <span :for={new <- @link.additions}>
      Link <strong data-game-tip={GameTips.gem(@revision, new.id)}>{new.name}</strong> (tier {new.tier}).
    </span>
    <%= case length(@link.additions) - length(@link.removed) do %>
      <% 1 -> %>
        Needs one open socket.
      <% 2 -> %>
        Needs two open sockets.
      <% _ -> %>
        No extra sockets needed.
    <% end %>
    """
  end

  attr :trial, :map, required: true
  attr :action, :atom, required: true
  attr :level, :integer, required: true
  attr :revision, :string, required: true

  def confirm(%{trial: %{scenario: :improve}} = assigns) do
    ~H"""
    <p :if={@action == :replace}>Only the passive tree changes. Your equipment, Skills, Gear and notes stay as they are.</p>
    <p :if={link = @trial.support}>
      The copy changes <.socket_changes link={link} revision={@revision} />
    </p>
    <%= if @trial.swaps != [] do %>
      <p>The copy equips these items from your collection.</p>
      <.substitutions swaps={@trial.swaps} />
    <% end %>
    """
  end

  def confirm(assigns) do
    trial = assigns.trial
    sets = Enum.sort_by(trial.applied, fn {set, _} -> {set != trial.set, set} end)
    assigns = assign(assigns, item: trial.equip, after_save: sets)

    ~H"""
    <div id="trial-save-details">
      <%= if @action == :copy do %>
        <p :if={@item}>
          <%= cond do %>
            <% @trial.move_from && @trial.move_from.interim == :move -> %>
              <strong>{@item.name}</strong>
              moves from {full_slot_name(@trial.move_from.slot)} to {full_slot_name(@item.slot)}.
              The interim item moves with it. <span :if={@trial.target}>This replaces the destination target.</span>
            <% @trial.target["item"] == @item.item -> %>
              <strong>{full_slot_name(@item.slot)} · {@item.name}</strong> stays the Gear target.
            <% @trial.target -> %>
              <strong>{full_slot_name(@item.slot)} · {@item.name}</strong> replaces the Gear target.
            <% true -> %>
              <strong>{full_slot_name(@item.slot)} · {@item.name}</strong> becomes an essential Gear target.
          <% end %>
          <%= if @item.instance do %>
            The copy equips your owned item<span :if={@item.label not in [nil, ""]}> “{@item.label}”</span>.
          <% else %>
            The item is hypothetical. Your equipped items stay unchanged.
          <% end %>
        </p>
        <p :if={@trial.move_from && @trial.move_from.interim != :move}>
          The copy removes this target from {full_slot_name(@trial.move_from.slot)}.
          <span :if={@trial.move_from.interim == :promote}>The interim item takes its place.</span>
        </p>
        <p :if={@trial.guide_warning} class="warning">Check the Gear targets. {@trial.guide_warning}</p>
        <p :for={slot <- @trial.empty}>The copy unequips the item in {full_slot_name(slot)}.</p>
        <p :if={@trial.omit && elem(@trial.omit, 1) != []}>
          The copy removes the tested item from Gear in {Enum.map_join(elem(@trial.omit, 1), ", ", &full_slot_name/1)}.
          An interim item takes its place where available.
        </p>
      <% else %>
        <p>Only the current passive tree changes. Skills, Gear, notes, milestones and equipped items stay unchanged.</p>
      <% end %>
      <div>
        <strong>After saving · Level {@level} · {Mechanics.label(@trial.outcome)}</strong>
        <p :for={{set, result} <- @after_save} id={"trial-saved-set-#{set}"}>
          Set {numeral(set)} · {status(result)}
          <span :if={sources(result)}> · {sources(result)}</span>
        </p>
        <p :for={reason <- Enum.uniq(Enum.flat_map(@after_save, fn {_, result} -> result.blockers end))} class="warning">
          {reason}
        </p>
      </div>
    </div>
    """
  end
end
