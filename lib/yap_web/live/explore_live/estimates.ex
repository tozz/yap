defmodule YapWeb.ExploreLive.Estimates do
  use YapWeb, :html
  alias Yap.Calculations.{Objective, Viper, WeaponDamage}
  alias YapWeb.ExploreLive.Results

  @ratings [life: "Maximum life", armour: "Armour", evasion: "Evasion", shield: "Energy shield"]

  attr :report, :map, required: true
  attr :partial, :boolean, required: true

  def character(assigns) do
    assigns = assign(assigns, labels: @ratings, values: assigns.report.ratings, viper: assigns.report.viper)

    ~H"""
    <section :if={@values} class="estimates" id="character-estimates">
      <% life = @values.life_sources %>
      <dl class="ratings">
        <div :for={{key, label} <- @labels}>
          <dt>{label}</dt>
          <dd id={"estimate-#{key}"}>
            {@values[key]}<small :if={@values.status[key] != :known}>{@values.status[key]}</small>
          </dd>
        </div>
      </dl>
      <p class="hint">
        Level {life.level} · {if @partial,
          do: "Partial estimates from known effects.",
          else: "Based on entered equipment and passives."}
      </p>
      <details id="life-breakdown">
        <summary>How life adds up</summary>
        <%= if life.fixed do %>
          <p>Chaos Inoculation sets maximum life to 1.</p>
        <% else %>
          <dl class="totals">
            <div>
              <dt>Base at level {life.level}</dt><dd>{life.base}</dd>
            </div>
            <div>
              <dt>From Strength</dt><dd>{signed(life.strength)}</dd>
            </div>
            <div>
              <dt>From equipment and passives</dt><dd>{signed(life.flat)}</dd>
            </div>
            <div :if={life.transferred > 0}>
              <dt>Converted to energy shield</dt><dd>−{amount(life.transferred)}</dd>
            </div>
            <div :if={life.increased != 0}>
              <dt>Increases and reductions</dt><dd>{signed(life.increased)}%</dd>
            </div>
            <div :if={life.final != 0}>
              <dt>More and less modifiers</dt><dd>{signed(life.final)}%</dd>
            </div>
          </dl>
        <% end %>
      </details>
      <section :if={@viper} id="viper-result">
        <h3>Viper Strike poison</h3>
        <%= if @viper.status == :calculated do %>
          <p class="hint">
            Average damage per second from one ordinary poison, before mitigation. Assumes a non-critical hit.
          </p>
          <div :for={hand <- @viper.hands} id={"viper-#{hand.side}"} class="hand">
            <strong :if={length(@viper.hands) > 1}>{hand_name(hand.side)}</strong>
            <dl class="totals">
              <%= for {name, hit} <- parts(hand) do %>
                <div>
                  <dt>{name}<small :if={hit.opening != hit.repeat}>Unpoisoned target</small></dt>
                  <dd>{amount(hit.opening)}</dd>
                </div>
                <div :if={hit.repeat != hit.opening}>
                  <dt>{if @viper.lethal, do: "Only Necrotic Poison remains", else: "Already poisoned"}</dt><dd>
                    {amount(hit.repeat)}
                  </dd>
                </div>
              <% end %>
            </dl>
          </div>
          <p>
            Lasts {amount(@viper.duration)} s · Ordinary poison limit
            <%= if @viper.burst_limit == @viper.limit or is_nil(hd(@viper.hands).burst) do %>
              {@viper.limit}
            <% else %>
              {@viper.limit} for the stab, {@viper.burst_limit} for the burst
            <% end %>
          </p>
          <p :if={@viper.provisional} class="warning">Provisional poison results depend on unverified equipment.</p>
          <p :if={@viper[:missing_inputs] not in [nil, []]} class="warning">
            Missing attribute rolls could change which items are active and how much poison you deal.
          </p>
          <p :if={@viper.lethal} class="hint">
            Lethal Venom blocks another ordinary poison until expiry. Each has a {@viper.reapply}% chance to return as a 16 s Necrotic Poison.
          </p>
          <p :if={@viper.all_damage} class="hint">{plaguefinger(Viper.elements(@viper))}</p>
          <p :if={Enum.all?(@viper.hands, &(&1.stab.eligible == 0))} class="warning">
            No damage from the verified effects contributes to poison.
          </p>
          <p :if={@viper.unverified > 0 || is_nil(hd(@viper.hands).burst)} class="warning">
            Only verified skill and support effects are included.
          </p>
          <details id="hit-breakdown">
            <summary>Damage by type</summary>
            <p>
              Average damage from the displayed weapon ranges. The burst requires a trigger. Each hand is shown separately.
            </p>
            <div :for={hand <- @viper.hands} class="hand">
              <strong :if={length(@viper.hands) > 1}>{hand_name(hand.side)}</strong>
              <%= for {name, hit} <- parts(hand) do %>
                <p>{name}</p>
                <dl class="totals">
                  <div :for={type <- WeaponDamage.types()} :if={Map.has_key?(hit.by_type, type)}>
                    <dt>
                      {String.capitalize(type)}<small :if={not @viper.all_damage and type not in ["physical", "chaos"]}>Hit only</small>
                    </dt>
                    <dd>{amount(hit.by_type[type])}</dd>
                  </div>
                  <div>
                    <dt>Contributes to poison</dt><dd>{amount(hit.eligible)}</dd>
                  </div>
                  <div>
                    <dt>Opening poison over {amount(@viper.duration)} s</dt><dd>{amount(hit.opening * @viper.duration)}</dd>
                  </div>
                </dl>
              <% end %>
            </div>
            <p>
              Excludes added damage on other items, gem quality, enemy effects, attack frequency and any Necrotic reapplications.
            </p>
          </details>
        <% else %>
          <p class="hint">{reason(@viper.status)}</p>
        <% end %>
      </section>
    </section>
    """
  end

  defp plaguefinger([]), do: "Plaguefinger is active. This estimate includes no elemental damage."
  defp plaguefinger(_), do: "Plaguefinger includes elemental damage in the poison."

  def reason(:level), do: "Enter the Viper Strike gem level under My equipment."
  def reason(:weapon), do: "Equip a usable dagger in this set."
  def reason(:main), do: "Enter the damage ranges on your main-hand dagger."
  def reason(:off), do: "Enter the damage ranges on your off-hand dagger."

  def reason(:unverified),
    do: "Weapon or item effects are unverified. Use a dagger base with verified requirements for this estimate."

  def reason(:blocked), do: "This setup prevents poison damage."
  def reason(:scaling), do: "This skill version has no verified damage values."

  def target_error(_, :set), do: "Choose a weapon set that will still be available on the proposed tree."
  def target_error(_, :weapon_level), do: "Raise the target level or equip a lower-level dagger."
  def target_error(_, :ratings), do: "Character ratings are unavailable for this version."
  def target_error(_, :skill), do: "Add Viper Strike to this weapon set in Skills, or choose another goal."
  def target_error(_, :fixed), do: "Chaos Inoculation fixes maximum life at 1. Exclude it or choose another goal."

  def target_error(_, :damage),
    do: "No eligible poison damage found among the verified effects. Check your dagger and Plaguefinger at this level."

  def target_error(_, :provisional),
    do:
      "This goal needs verified equipment. An unsupported unique or unknown item requirements can prevent a reliable result."

  def target_error(_, :absent), do: "This set was unavailable."

  def target_error(key, :base) do
    "No usable #{String.downcase(Objective.primary_label(key))} found. Check the ratings on your equipment and any conversions."
  end

  def target_error(_, :invalid), do: "Check this snapshot and its weapon set."
  def target_error(_, status), do: reason(status)

  def target_amount(key, %{value: value, status: status} = measurement) do
    unit = if key in [:viper_opening, :viper_limit] and is_number(value), do: "/s", else: ""

    suffix =
      cond do
        status == :provisional -> " provisional"
        status == :partial or measurement[:partial] == true -> " partial"
        true -> ""
      end

    amount(value) <> unit <> suffix
  end

  attr :result, :map, required: true
  attr :saved_level, :integer, default: nil

  def target(assigns) do
    assigns = assign(assigns, key: assigns.result.key, value: assigns.result.after)

    ~H"""
    <div class="goal-result">
      <p>
        {Objective.primary_label(@key)} · Set {Results.numeral(@result.set)}
        <span :if={@saved_level}> · Character level {@saved_level}</span>
      </p>
      <strong :if={is_number(@result.before.value) or is_number(@value.value)}>
        {target_amount(@key, @result.before)} → {target_amount(@key, @value)}
      </strong>
      <p :if={is_nil(@result.before.value) and @result.before.status != @value.status} class="hint">
        Starting tree · {starting_reason(@key, @result.before.status)}
      </p>
      <p :if={@value.status not in [:known, :partial]} class="warning">{target_error(@key, @value.status)}</p>
      <%= if !@saved_level do %>
        <p :if={@value[:limit]} class="hint">
          <%= if @key == :viper_limit do %>
            {if @value.limit == 1, do: "One opening poison", else: "One opening poison and #{repeat_count(@value.limit)}"} at the ordinary limit.
          <% else %>
            One stab against an unpoisoned enemy.
          <% end %>
          Each poison lasts {amount(@value.duration)} s.
          <%= if @value.dual do %>
            Averaged across both daggers.
          <% end %>
          <%= if @value.all_damage do %>
            {plaguefinger(@value.elements)}
          <% end %>
          <%= if @value.lethal do %>
            Lethal Venom caps ordinary poisons at one.
          <% end %>
          Excludes bursts, Necrotic Poison and enemy mitigation.
        </p>
        <p :if={@value[:missing_equipment]} class="hint">
          Missing attribute rolls could change which items are active.
        </p>
        <p :if={@value[:unverified_supports]} class="hint">Unverified support effects are excluded.</p>
        <p :if={@value.status == :partial && !@value[:limit]} class="hint">
          Only known values contribute to this estimate.
        </p>
      <% end %>
    </div>
    """
  end

  defp starting_reason(_, :weapon), do: "No usable dagger in this set."
  defp starting_reason(_, :blocked), do: "Poison damage was blocked."
  defp starting_reason(_, :unverified), do: "The active weapon effects were unverified."
  defp starting_reason(_, :skill), do: "Viper Strike was unavailable in this set."
  defp starting_reason(_, :main), do: "Missing main-hand damage ranges."
  defp starting_reason(_, :off), do: "Missing off-hand damage ranges."
  defp starting_reason(key, status), do: target_error(key, status)

  defp repeat_count(2), do: "one repeat"
  defp repeat_count(n), do: "#{n - 1} repeats"

  defp parts(hand), do: Enum.reject([{"Initial stab", hand.stab}, {"Virulent Burst", hand.burst}], &is_nil(elem(&1, 1)))
  defp hand_name(:main), do: "Main hand"
  defp hand_name(:off), do: "Off hand"

  def amount(nil), do: "—"
  def amount({value, status}), do: "#{amount(value)} #{status}"
  def amount(n) when is_integer(n), do: Integer.to_string(n)
  def amount(n) when n > 0 and n < 0.01, do: "<0.01"
  def amount(n), do: :erlang.float_to_binary(n, [:compact, decimals: 2]) |> String.trim_trailing(".0")
  defp signed(value) when value > 0, do: "+#{value}"
  defp signed(value), do: to_string(value)

  def changes(deltas) do
    labels =
      for side <- [:main, :off],
          {part, label} <- [stab: "Stab", burst: "Burst"],
          {key, scenario} <- [opening: "opening", repeat: "repeat", necrotic_only: "only Necrotic Poison present · new"],
          do: {{side, part, key}, "#{hand_name(side)} · #{label} · #{scenario} poison/s"}

    entries =
      @ratings ++
        [duration: "Poison duration (s)", limit: "Stab poison limit", burst_limit: "Burst poison limit"] ++ labels

    for {key, label} <- entries,
        {old, next} <- List.wrap(deltas[key]),
        amount(old) != amount(next),
        not duplicate?(key, deltas) do
      {label, amount(old), amount(next)}
    end
  end

  defp duplicate?({side, part, scenario} = key, deltas) when scenario != :opening,
    do: deltas[key] == deltas[{side, part, :opening}]

  defp duplicate?(_, _), do: false
end
