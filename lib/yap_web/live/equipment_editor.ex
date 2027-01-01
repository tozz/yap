defmodule YapWeb.EquipmentEditor do
  @moduledoc """
  One measurement form for a stash copy and a proposed Explore loadout.
  The caller fixes the instance, catalogue and destination before editing.
  """
  use YapWeb, :live_component
  alias Yap.{Explore, Gear, Stash}
  alias Yap.Calculations.{Equipment, WeaponDamage}
  alias Yap.Calculations.Mechanics.Quivers
  alias YapWeb.ExploreLive.Results

  @impl true
  def update(%{entry: entry} = assigns, %{assigns: %{entry: entry}} = socket) do
    {:ok, assign(socket, assigns)}
  end

  def update(%{entry: %{id: instance, item: item, data: data}} = assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, gear} = Gear.fetch(assigns.revision)
    {:ok, details} = Equipment.describe(gear, item.id)

    {:ok, picker} = Gear.Picker.fetch(gear["patch"], assigns.revision)
    record = picker.items[item.id]
    gems = if assigns[:workspace], do: GameTips.revision(assigns.workspace), else: picker.repoe_revision

    data = Explore.Collection.editable(gear, data)
    raw = Map.merge(%{"item" => item.id, "label" => "", "rolls" => %{}}, Map.drop(data, [:measured, :excluded]))

    editing = %{
      held: Map.keys(assigns.entry.data[:excluded] || %{}) -- Map.keys(data[:excluded] || %{}),
      id: instance,
      item: item,
      details: details,
      effects: record.effects,
      effect_tips: Gear.Picker.effect_tips(record, gems),
      excluded: data[:excluded] || %{},
      form: to_form(raw, as: :equipment),
      paste_form: to_form(%{"text" => ""}, as: :equipment)
    }

    {:ok, socket |> assign(editing: editing, error: nil, paste: nil, invalid_range: nil) |> preview(raw)}
  end

  @impl true
  def handle_event(
        "read-damage",
        %{"equipment" => %{"text" => text}},
        %{assigns: %{editing: %{details: %{weapon: true}} = editing}} = socket
      ) do
    case WeaponDamage.parse(text) do
      {:ok, damage} ->
        raw = Map.put(editing.form.params, "damage", damage)
        {:noreply, socket |> assign(:paste, :read) |> draft(raw) |> preview(raw)}

      :ambiguous ->
        {:noreply,
         assign(
           socket,
           :paste,
           "The copy groups elemental damage together. Enter each range below using the colours on your weapon."
         )}

      :error ->
        {:noreply,
         assign(
           socket,
           :paste,
           "No usable ranges found. Paste the English weapon properties or enter the ranges below."
         )}
    end
  end

  def handle_event(event, %{"equipment" => fields} = params, %{assigns: %{editing: %{id: id, item: item}}} = socket)
      when is_map(fields) and event in ["save", "compare"] do
    s = socket.assigns

    raw = %{
      "item" => item.id,
      "label" => Map.get(fields, "label", ""),
      "rolls" => rolls(Map.get(fields, "rolls", %{})),
      "damage" => damage(Map.get(fields, "damage", %{})),
      "required_level" => fields["required_level"]
    }

    socket = draft(socket, raw)

    with {:ok, ranges} <- WeaponDamage.validate(raw["damage"]),
         status when status in [:ok, :missing] <- Quivers.damage_status(s.editing.details, ranges) do
      case {event, params["intent"]} do
        {"compare", _} -> {:noreply, preview(socket, raw)}
        {"save", _} when not is_nil(s.stash) -> save(socket, {:save, id, raw})
        {"save", "spare"} when is_nil(id) -> save(socket, {:spare, nil, raw, s.slot, s.at, s.set})
        {"save", _} -> save(socket, {:save, id, raw, s.slot, s.at, s.set})
      end
    else
      {:invalid, type, notice} ->
        {:noreply, assign(socket, changes: [], invalid_range: type, error: notice)}

      :error ->
        range =
          Enum.find(WeaponDamage.types(), fn type ->
            is_map(raw["damage"]) and WeaponDamage.validate(Map.take(raw["damage"], [type])) == :error
          end)

        {:noreply,
         assign(socket,
           changes: [],
           invalid_range: range,
           error: "Enter both damage values with the minimum first, or leave both blank."
         )}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  # LiveView tracks untouched nested inputs separately from their values.
  # Those keys describe the form and must not enter the item validator.
  defp rolls(values) when is_map(values) do
    Map.reject(values, fn
      {"_unused_" <> _, ""} -> true
      _ -> false
    end)
  end

  defp rolls(_), do: nil

  defp damage(values) when is_map(values) do
    Map.new(rolls(values), fn {type, bounds} -> {type, rolls(bounds)} end)
  end

  defp damage(_), do: nil

  # A valid pair can be pasted over a half-entered pair. Keep the other
  # fields from the latest edit even when no preview could be computed.
  # Never echo arbitrary payload shapes into input values.
  defp draft(socket, raw) do
    editing = socket.assigns.editing
    keys = Enum.map(Equipment.fields(editing.details), fn {key, _, _} -> to_string(key) end)

    if field?(raw["label"]) and field?(raw["required_level"]) and
         fields?(raw["rolls"], keys) and is_map(raw["damage"]) and
         Enum.all?(raw["damage"], fn {type, pair} ->
           type in WeaponDamage.types() and fields?(pair, WeaponDamage.bounds())
         end) do
      assign(socket, editing: %{editing | form: to_form(raw, as: :equipment)}, invalid_range: nil)
    else
      socket
    end
  end

  defp fields?(values, keys) do
    is_map(values) and Enum.all?(values, fn {key, value} -> key in keys and field?(value) end)
  end

  defp field?(value), do: is_nil(value) or is_integer(value) or (is_binary(value) and byte_size(value) <= 160)

  defp preview(%{assigns: %{stash: pin}} = socket, _raw) when not is_nil(pin) do
    assign(socket, changes: [], error: nil)
  end

  defp preview(socket, raw) do
    s = socket.assigns
    action = {:save, s.editing.id, raw, s.slot, s.at, s.set}

    case Explore.preview(s.current_scope, s.workspace, action) do
      {:ok, changes} ->
        assign(socket, changes: changes, error: nil)

      {:error, :stale} ->
        send(self(), :stale_equipment)
        assign(socket, changes: [])

      {:error, reason} ->
        assign(socket, changes: [], error: error(reason))
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      assign(socket, changes: [], error: "Could not compare this item. Please try again.")
  end

  defp save(socket, action) do
    s = socket.assigns

    result =
      if s.stash do
        Stash.change(s.current_scope, s.stash, action)
      else
        Explore.change(s.current_scope, s.workspace, action)
      end

    case result do
      {:ok, value} ->
        send(self(), if(s.stash, do: {:stashed, s.revision, value}, else: {:equipped, value}))
        {:noreply, socket}

      {:error, :stale} ->
        send(self(), :stale_equipment)
        {:noreply, socket}

      {:error, reason} ->
        {:noreply, assign(socket, error: error(reason))}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, assign(socket, error: "Could not save your equipment. Please try again.")}
  end

  defp error(:duplicate), do: "This item is already equipped in this set. Add a second copy to wear both."
  defp error(:catalogue_changed), do: "This build now uses another Gear version. Go back to choose the item again."
  defp error(:full), do: "This collection has 300 items. Remove an unused item to add another."
  defp error(_), do: "Check the selected item and roll ranges, then try again."

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="measurement-editor">
      <% details = @editing.details %>
      <div class="selection" tabindex="-1" id="selected-item" phx-mounted={JS.focus()}>
        <span class="gear-art"><img src={@editing.item.icon} alt="" /></span>
        <div>
          <h3>{@editing.item.name}</h3>
          <p>{GameTips.item(@editing.item, Results.item_subtitle(@editing.item))}</p>
          <p>
            {Results.item_requirements(
              details.requirements,
              @editing.form[:required_level].value,
              Yap.Calculations.Requirements.attributes_verified?(details)
            )}
          </p>
        </div>
      </div>
      <p :if={map_size(@editing.excluded) > 0} class="warning" id="excluded-measurements">
        These saved values fall outside the verified ranges and are excluded from calculations. {Results.roll_summary(
          @editing.excluded
        )}. Saving this item replaces them with the values below.
      </p>
      <p :if={@editing.held != []} class="hint" id="held-measurements">
        This build can’t verify every bonus. Your stash keeps the values you enter here.
      </p>
      <details :if={details.weapon} class="paste" id="weapon-paste" phx-mounted={JS.ignore_attributes("open")}>
        <summary>Paste weapon damage</summary>
        <.form for={@editing.paste_form} id="read-weapon" phx-submit="read-damage" phx-target={@myself}>
          <.input
            type="textarea"
            field={@editing.paste_form[:text]}
            id="weapon-text"
            label="Copied item text"
            rows="3"
            autocomplete="off"
            maxlength="8192"
            required
          />
          <div class="form-actions">
            <button class="btn soft" type="submit">Fill damage ranges</button>
            <span class="hint">Replaces the ranges below. Only the numbers are kept.</span>
          </div>
          <p :if={@paste == :read} role="status">Ranges filled. Check each type before saving.</p>
          <p :if={is_binary(@paste)} class="warning" role="alert">{@paste}</p>
        </.form>
      </details>
      <.form for={@editing.form} id="owned-item" phx-submit="save" phx-change="compare" phx-target={@myself}>
        <div class="fields">
          <ul :if={@editing.effects != []} class="effects">
            <li :for={effect <- @editing.effects} data-game-tip={@editing.effect_tips[effect]}>
              {GameTips.item(@editing.item, effect)}<small :if={effect in details.outside}> · Not calculated in item totals</small>
            </li>
          </ul>
          <div class="rolls">
            <.input
              field={@editing.form[:label]}
              label="Nickname (optional)"
              maxlength="40"
              autocomplete="off"
              phx-debounce="blur"
            />
            <.input
              field={@editing.form[:required_level]}
              label="Required level"
              type="number"
              placeholder={details.requirements.level || "Unknown"}
              min={max(details[:quiver][:level] || details.requirements.level || 1, 1)}
              max="100"
              step="1"
              autocomplete="off"
              phx-debounce="240"
            />
          </div>
          <section :if={details.weapon || details[:quiver]} class="damage" id="weapon-ranges">
            <%= if details[:quiver] do %>
              <h3>Added attack damage</h3>
              <p class="hint">
                Enter the quiver’s totals, including its implicit. Leave the bow’s damage out.
                Add the required level above so YAP can verify this copy.
              </p>
            <% else %>
              <h3>Weapon damage</h3>
              <p class="hint">
                Enter every range shown on the weapon. Omit absent types. Leave all blank if unknown.
              </p>
            <% end %>
            <div class="ranges">
              <span></span><span>Min</span><span>Max</span>
              <%= for type <- WeaponDamage.types() do %>
                <span>{String.capitalize(type)}</span>
                <.input
                  :for={bound <- WeaponDamage.bounds()}
                  type="number"
                  aria-label={"#{String.capitalize(type)} damage #{bound}"}
                  errors={if @invalid_range == type and bound == "max", do: ["Check both values."], else: []}
                  id={"damage-#{type}-#{bound}"}
                  name={"#{@editing.form[:damage].name}[#{type}][#{bound}]"}
                  value={@editing.form[:damage].value[type][bound]}
                  min="0"
                  max="99999"
                  step="1"
                  autocomplete="off"
                  phx-debounce="240"
                />
              <% end %>
            </div>
          </section>
          <section :if={details.defences != []}>
            <h3>Displayed defences</h3>
            <p class="hint">Use the totals at the top of the item, including quality.</p>
            <div class="rolls">
              <.input
                :for={{key, label, range} <- details.defences}
                type="number"
                label={label}
                min={range.first}
                max={range.last}
                autocomplete="off"
                phx-debounce="240"
                id={"roll-#{key}"}
                name={"equipment[rolls][#{key}]"}
                value={@editing.form.params["rolls"][to_string(key)]}
              />
            </div>
          </section>
          <%= if details.bonuses != [] do %>
            <p>Enter the bonuses on your item, including implicits. Leave unknown values blank.</p>
            <div class="rolls">
              <.input
                :for={{key, label, range} <- Equipment.bonuses(details)}
                type="number"
                label={label}
                min={range.first}
                max={range.last}
                step="1"
                autocomplete="off"
                phx-debounce="240"
                id={"roll-#{key}"}
                name={"equipment[rolls][#{key}]"}
                placeholder={if range.first > 0, do: "#{range.first}–#{range.last}"}
                value={@editing.form.params["rolls"][to_string(key)]}
              />
            </div>
          <% end %>
          <p :if={@editing.id} class="hint">Edits affect every build using this item.</p>
        </div>
        <section :if={is_nil(@stash)} id="equipment-preview" aria-live="polite">
          <h3>If equipped</h3>
          <Results.changes
            :for={change <- @changes}
            revision={GameTips.revision(@workspace)}
            change={change}
            weights={@weights}
          />
        </section>
        <div class="form-actions">
          <p :if={@error} id="equipment-error" class="warning" role="alert">
            <strong :if={@invalid_range}>{String.capitalize(@invalid_range)} damage · </strong>{@error}
          </p>
          <button type="button" class="btn" id="item-back" phx-click={@back}>Back</button>
          <button
            :if={is_nil(@stash) and is_nil(@editing.id)}
            class="btn soft"
            name="intent"
            value="spare"
            id="save-spare"
            type="submit"
          >Keep as spare</button>
          <button type="submit" class="btn primary" id="save-equipment" phx-disable-with="Saving…">{@submit_label}</button>
        </div>
      </.form>
    </div>
    """
  end
end
