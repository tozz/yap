defmodule YapWeb.ExploreLive.Results do
  use YapWeb, :html
  alias Yap.Calculations.Objective
  alias YapWeb.ExploreLive.{Estimates, Passives}

  @names %{
    "helmet" => "Helmet",
    "body" => "Body armour",
    "gloves" => "Gloves",
    "boots" => "Boots",
    "amulet" => "Amulet",
    "belt" => "Belt",
    "ring1" => "Ring 1",
    "ring2" => "Ring 2"
  }
  @equipment_metrics [
    {:life, "Flat life", ""},
    {:armour, "Flat armour", ""},
    {:final_life, "More or less life", "%"},
    {:life_to_shield, "Life converted to energy shield", "%"},
    {:evasion_as_armour, "Evasion gained as armour", "%"},
    {:life_percent, "Maximum life modifier", "%"},
    {:mana_percent, "Maximum mana modifier", "%"},
    {:shield, "Flat energy shield", ""},
    {:shield_percent, "Energy shield modifier", "%"},
    {:evasion, "Flat evasion", ""},
    {:evasion_percent, "Evasion modifier", "%"},
    {:armour_percent, "Armour modifier", "%"},
    {:spirit, "Spirit", ""},
    {:spirit_percent, "Spirit modifier", "%"},
    {:cost_efficiency, "Cost efficiency", "%"},
    {:companion_efficiency, "Companion reservation efficiency", "%"},
    {:physical_min_per_spirit, "Minimum physical damage per 10 Spirit", ""},
    {:physical_max_per_spirit, "Maximum physical damage per 10 Spirit", ""},
    {:companion_weapon_damage, "Main-hand damage added to companion attacks", "%"},
    {:marked_companion_damage, "Companion damage against your Marked targets", "%"},
    {:requirements, "Item attribute requirements", "%"},
    {:weapon_requirements, "Martial weapon attribute requirements", "%"},
    {:focus_effect, "Bonuses from a focus", "%"},
    {:quiver_effect, "Bonuses from a quiver", "%"},
    {:jewellery_effect, "Bonuses from rings and amulets", "%"},
    {:fire, "Fire resistance", "%"},
    {:cold, "Cold resistance", "%"},
    {:lightning, "Lightning resistance", "%"},
    {:chaos, "Chaos resistance", "%"},
    {:attack_damage, "Attack damage", "%"},
    {:area_damage, "Area damage", "%"},
    {:attack_area_damage, "Attack area damage", "%"},
    {:bow_skill_damage, "Damage with bow skills", "%"},
    {:dagger_damage, "Dagger damage", "%"},
    {:one_handed_damage, "One-handed weapon damage", "%"},
    {:one_handed_melee_damage, "One-handed melee weapon damage", "%"},
    {:dual_attack_damage, "Attack damage while dual wielding", "%"},
    {:attack_as_chaos, "Attack damage as extra chaos", "%"},
    {:extra_chaos, "Damage as extra chaos", "%"},
    {:extra_physical, "Damage as extra physical", "%"},
    {:extra_fire, "Damage as extra fire", "%"},
    {:extra_cold, "Damage as extra cold", "%"},
    {:extra_lightning, "Damage as extra lightning", "%"},
    {:physical_as_chaos, "Physical damage as extra chaos", "%"},
    {:physical_as_fire, "Physical damage as extra fire", "%"},
    {:physical_as_lightning, "Physical damage as extra lightning", "%"},
    {:elemental_as_fire, "Elemental damage as extra fire", "%"},
    {:elemental_as_lightning, "Elemental damage as extra lightning", "%"},
    {:elemental_as_cold, "Elemental damage as extra cold", "%"},
    {:cold_as_lightning, "Cold damage as extra lightning", "%"},
    {:lightning_as_cold, "Lightning damage as extra cold", "%"},
    {:physical_damage, "Physical damage", "%"},
    {:skill_speed, "Skill speed", "%"},
    {:critical_unique, "Critical damage bonus against unique enemies", "%"},
    {:hit_unique, "Hit damage against unique enemies", "%"},
    {:attack_speed, "Attack speed", "%"},
    {:poison_chance, "Chance to poison on hit", "%"},
    {:decay, "Decay inflicted", "%"},
    {:poison, "Poison magnitude", "%"},
    {:duration, "Poison duration", "%"},
    {:final_poison_duration, "Poison duration multiplier adjustment", "%"},
    {:faster, "Faster poison damage", "%"},
    {:extra_poison, "Additional poison capacity", ""},
    {:opening, "Magnitude against unpoisoned enemies", "%"},
    {:opening_chance, "Chance to poison unpoisoned enemies", "%"},
    {:slowed_duration, "Duration against slowed enemies", "%"},
    {:maim, "Chance to Maim poisoned enemies on attack hit", "%"},
    {:wither, "Chance to Wither on hit per Necrotic Poison", "%"},
    {:reapply, "Chance to reapply as Necrotic Poison on expiry", "%"}
  ]
  # Every weighted passive bonus is also visible in the equipment report
  # and in before/after comparisons. Keep more specific report labels.
  @metrics @equipment_metrics ++
             for(
               {key, label, _} <- Objective.priorities(),
               key != :refunds,
               not List.keymember?(@equipment_metrics, key, 0),
               do: {key, label, "%"}
             )

  def metrics(report, context, set) do
    for {key, label, unit} <- @metrics, metric = report.metrics[key], is_integer(metric.value) do
      sources =
        for {name, entries} <- Enum.sort(Enum.group_by(metric.sources, & &1.source.name)) do
          descriptions =
            for %{source: %{type: :passive, key: id}} <- entries, uniq: true do
              Passives.equipped(context, set, id).tip
            end

          {name, if(descriptions != [], do: Enum.join(descriptions, "\n\n"))}
        end

      %{key: key, label: label, value: display({metric.value, metric.status}, unit), sources: sources}
    end
  end

  attr :change, :map, required: true
  attr :weights, :map, default: %{}
  attr :revision, :string, required: true

  def changes(assigns) do
    attrs =
      for key <- [:str, :dex, :int],
          {old, next} <- List.wrap(assigns.change.attributes[key]),
          do: {String.upcase(to_string(key)), old || "—", next}

    bonuses =
      for {key, label, unit} <- @metrics,
          {old, next} <- List.wrap(assigns.change.metrics[key]),
          meaningful?(old, next),
          do: {key, {label, display(old, unit), display(next, unit)}}

    {goals, others} = Enum.split_with(bonuses, fn {key, _} -> Map.has_key?(assigns.weights, key) end)
    goals = Enum.sort_by(goals, fn {key, _} -> assigns.weights[key] end, :desc)
    calculated = Estimates.changes(assigns.change.calculated)
    assigns = assign(assigns, :rows, Keyword.values(goals) ++ calculated ++ attrs ++ Keyword.values(others))

    ~H"""
    <div class="build-changes">
      <strong>Set {numeral(@change.set)}</strong>
      <p :if={@rows == []} class="hint">No change to known bonuses.</p>
      <dl :if={@rows != []}>
        <div :for={{label, old, next} <- @rows}>
          <dt>{label}</dt>
          <dd><span>{old}</span> → {next}</dd>
        </div>
      </dl>
      <p :for={{slot, messages} <- Enum.sort(@change.blocked)} class="warning">
        {slot_name(slot)} · {Enum.join(messages, " ")}
      </p>
      <p :for={slot <- @change.unverified} class="warning">{slot_name(slot)} · Requirements unverified</p>
      <p :for={slot <- @change.unblocked}>{slot_name(slot)} now meets its known requirements.</p>
      <div :for={skill <- @change.skills}>
        <strong data-game-tip={GameTips.gem(@revision, skill.name)}>{skill.name}</strong>
        <.weapon_check skill={skill} />
      </div>
      <p :for={text <- @change.lost} class="hint">Removed · {text}</p>
      <p :for={text <- @change.gained}>{text}</p>
      <p :if={@change.viper_issue} class="hint">{Estimates.reason(@change.viper_issue)}</p>
      <p :if={@change.incomplete} class="hint">Some rolls, effects or requirements are unverified.</p>
    </div>
    """
  end

  attr :skill, :map, required: true

  def weapon_check(assigns) do
    ~H"""
    <%= case @skill.weapon do %>
      <% :missing -> %>
        <p class="warning">Needs {Enum.join(@skill.requires, " or ")} in this set.</p>
      <% :matched -> %>
        <p>Weapon type matches.</p>
      <% :unknown -> %>
        <p>Weapon requirement unverified.</p>
      <% :unrestricted -> %>
        <p>No weapon restriction listed.</p>
    <% end %>
    """
  end

  defp meaningful?({nil, _}, {nil, _}), do: false
  defp meaningful?(_, _), do: true
  defp display({nil, :unknown}, _), do: "Unknown"
  defp display({nil, _}, _), do: "—"
  defp display({n, :blocked}, unit), do: signed(n) <> unit <> " blocked"
  defp display({n, :converted}, unit), do: signed(n) <> unit <> " converted"
  defp display({n, :partial}, unit), do: signed(n) <> unit <> " known"
  defp display({n, :provisional}, unit), do: signed(n) <> unit <> " provisional"
  defp display({n, :conditional}, unit), do: signed(n) <> unit <> " conditional"
  defp display({n, _}, unit), do: signed(n) <> unit

  defp signed(value) when value > 0, do: "+#{value}"
  defp signed(value), do: to_string(value)

  def slot_name("main" <> _), do: "Main hand"
  def slot_name("off" <> _), do: "Off hand"
  def slot_name(slot), do: Map.fetch!(@names, slot)

  def full_slot_name("main" <> set = slot), do: "Set #{numeral(set)} · #{slot_name(slot)}"
  def full_slot_name("off" <> set = slot), do: "Set #{numeral(set)} · #{slot_name(slot)}"
  def full_slot_name(slot), do: slot_name(slot)

  # The catalogue subtitle contains the base level. A measured copy may
  # require a higher level, so present only one requirement in each view.
  def item_subtitle(item, level \\ nil) do
    parts = item.detail |> String.split(" · ") |> Enum.reject(&String.starts_with?(&1, "Level "))
    parts = if level && level > 0, do: parts ++ ["Level #{level}"], else: parts
    Enum.join(parts, " · ")
  end

  def item_requirements(requirements, recorded, verified) do
    level = if recorded in [nil, ""], do: requirements.level, else: recorded
    heading = if level, do: "Requires level #{level}", else: "Level unknown"

    attributes =
      if verified do
        for key <- [:str, :dex, :int], (requirements[key] || 0) > 0 do
          "#{requirements[key]} #{String.upcase(to_string(key))}"
        end
      else
        ["Attribute requirements unverified"]
      end

    Enum.join([heading | attributes], " · ")
  end

  def item_details(item, entry) do
    review = if map_size(entry[:excluded] || %{}) > 0, do: "Check saved rolls"

    [item[:variant], entry["label"], roll_summary(entry["rolls"]), review | damage_ranges(entry["damage"])]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  def roll_summary(rolls) do
    rolls |> Enum.sort() |> Enum.map_join(" · ", fn {key, amount} -> roll(key, amount) end)
  end

  defp damage_ranges(damage) do
    for type <- Yap.Calculations.WeaponDamage.types(), range = damage[type] do
      "#{range["min"]}–#{range["max"]} #{type}"
    end
  end

  defp roll("damage", ranges), do: Enum.join(damage_ranges(ranges), " · ")
  defp roll("elemental_resistances", amount), do: "#{amount}% to all elemental resistances"
  defp roll("required_level", amount), do: "Requires level #{amount}"
  defp roll("marked_companion_damage", amount), do: "#{amount}% increased companion damage against targets you Mark"
  defp roll("quiver_effect", amount), do: "#{amount}% increased quiver bonuses"
  defp roll("bow_skill_damage", amount), do: "#{amount}% increased damage with bow skills"
  defp roll("accuracy_percent", amount), do: "#{amount}% increased accuracy rating"
  defp roll("projectile_speed", amount), do: "#{amount}% increased projectile speed"
  defp roll("poison", amount), do: "#{amount}% increased poison magnitude"
  defp roll("extra_chaos", amount), do: "#{amount}% gained as extra chaos damage"
  defp roll("totem_life", amount), do: "#{amount}% increased totem life"
  defp roll("physical_min_per_spirit", amount), do: "#{amount} min physical per 10 Spirit"
  defp roll("physical_max_per_spirit", amount), do: "#{amount} max physical per 10 Spirit"
  defp roll(key, amount) when key in ~w(attack_speed poison_chance), do: "#{amount}% #{String.replace(key, "_", " ")}"
  defp roll(key, amount) when key in ~w(fire cold lightning chaos), do: "#{amount}% #{key} resistance"
  defp roll("all", amount), do: "#{amount} to all attributes"
  defp roll("shield", amount), do: "#{amount} energy shield"
  defp roll("spirit", amount), do: "#{amount} Spirit"
  defp roll(key, amount) when key in ~w(str dex int), do: "#{amount} #{String.upcase(key)}"
  defp roll(key, amount), do: "#{amount} #{key}"

  def benefits(entries) do
    Enum.map_join(entries, " · ", fn {key, value} ->
      sign = if value > 0, do: "+", else: ""
      "#{sign}#{value}% #{String.downcase(Objective.priority_label(key))}"
    end)
  end

  def numeral(set), do: %{"1" => "I", "2" => "II", "3" => "III"}[set]
end
