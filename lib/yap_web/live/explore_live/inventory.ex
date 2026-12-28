defmodule YapWeb.ExploreLive.Inventory do
  use YapWeb, :live_component

  alias Yap.{Explore, Gear, Trees}
  alias Yap.Calculations.{Equipment, WeaponDamage}
  alias Yap.Explore.Goals
  alias Yap.Gear.Picker
  alias YapWeb.ExploreLive.Results

  @impl true
  def update(assigns, socket) do
    ws = assigns.workspace
    {:ok, picker} = Picker.fetch(ws.plan["version"], ws.revision)
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    {goal, _} = Goals.restore(tree, ws.plan["class"], Explore.snapshot(ws, assigns.at), ws.goals)

    selected = ws.slots[assigns.slot]
    labels = Explore.Collection.labels(ws.items)

    owned =
      for {id, entry} <- ws.items,
          item = Equipment.catalogue_item(picker, entry["item"]),
          assigns.slot in item.slots do
        label = Results.item_details(item.summary, Map.put(entry, "label", labels[id]))

        %{id: id, label: label, item: item.summary, search: Picker.search_text(item, label)}
      end
      |> Enum.sort_by(&{&1.id != selected, &1.item.name, &1.label, &1.id})

    {:ok,
     socket
     |> assign(assigns)
     |> assign(collection: owned, selected: selected, weights: goal.weights, editing: nil, error: nil, deleting: nil)
     |> search("", 0)}
  end

  @impl true
  def handle_event("find", %{"query" => query}, socket) when is_binary(query) and byte_size(query) <= 320 do
    {:noreply, search(socket, query, 0)}
  end

  def handle_event("page", %{"direction" => direction}, socket) when direction in ~w(next previous) do
    %{offset: offset, page: page, query: query} = socket.assigns
    next = if direction == "next", do: offset + length(page.items), else: max(0, offset - 30)

    if next < page.total do
      {:noreply, socket |> search(query, next) |> assign(:page_focus, true)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("new", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.page.items, &(&1.id == id)) do
      nil -> {:noreply, socket}
      summary -> edit(socket, nil, summary, %{})
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.owned, &(&1.id == id)) do
      nil -> {:noreply, socket}
      owned -> edit(socket, id, owned.item, socket.assigns.workspace.items[id])
    end
  end

  def handle_event("more-owned", _, socket), do: {:noreply, update(socket, :limit, &(&1 + 8))}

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

    case WeaponDamage.validate(raw["damage"]) do
      {:ok, _} ->
        case {event, params["intent"]} do
          {"compare", _} -> {:noreply, preview(socket, raw)}
          {"save", "spare"} when is_nil(id) -> change(socket, {:spare, nil, raw, s.slot, s.at, s.set})
          {"save", _} -> change(socket, {:save, id, raw, s.slot, s.at, s.set})
        end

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

  def handle_event("back", _, socket), do: {:noreply, assign(socket, editing: nil, error: nil, deleting: nil)}
  def handle_event("unequip", _, socket), do: change(socket, {:unequip, socket.assigns.slot})

  def handle_event("remove", %{"id" => id}, socket) when is_binary(id) do
    case Enum.find(socket.assigns.owned, &(&1.id == id)) do
      nil -> {:noreply, socket}
      owned -> {:noreply, assign(socket, deleting: owned, error: nil)}
    end
  end

  def handle_event("delete", %{"id" => id}, %{assigns: %{deleting: %{id: id}}} = socket),
    do: change(socket, {:delete, id})

  def handle_event("release", %{"id" => id}, %{assigns: %{deleting: %{id: id}}} = socket),
    do: change(socket, {:release, id})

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

  defp edit(socket, instance, item, data) do
    {:ok, gear} = Gear.fetch(socket.assigns.workspace.revision)
    {:ok, details} = Equipment.describe(gear, item.id)
    raw = Map.merge(%{"item" => item.id, "label" => "", "rolls" => %{}}, Map.drop(data, [:measured, :excluded]))

    editing = %{
      id: instance,
      item: item,
      details: details,
      excluded: data[:excluded] || %{},
      form: to_form(raw, as: :equipment),
      paste_form: to_form(%{"text" => ""}, as: :equipment)
    }

    {:noreply, socket |> assign(editing: editing, error: nil, paste: nil, invalid_range: nil) |> preview(raw)}
  end

  defp preview(socket, raw) do
    s = socket.assigns
    action = {:save, s.editing.id, raw, s.slot, s.at, s.set}

    case Explore.preview(s.current_scope, s.workspace, action) do
      {:ok, changes} ->
        assign(socket, changes: changes, error: nil)

      {:error, reason} ->
        assign(socket, changes: [], error: error(reason))
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      assign(socket, changes: [], error: "Could not compare this item. Please try again.")
  end

  defp search(socket, query, offset) do
    s = socket.assigns
    page = Equipment.search(s.workspace.plan["version"], s.workspace.revision, s.slot, query, offset)
    words = Picker.search_terms(query)
    owned = Enum.filter(s.collection, &Picker.matches?(&1.search, words))

    assign(socket, page: page, query: query, offset: offset, owned: owned, limit: 8, page_focus: false)
  end

  defp change(socket, action) do
    s = socket.assigns

    case Explore.change(s.current_scope, s.workspace, action) do
      {:ok, ws} ->
        send(self(), {:equipped, ws})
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
  defp error(:full), do: "This collection has 300 items. Remove an unused item to add another."
  defp error(:equipped), do: "Unequip this item from every build before removing it."
  defp error(_), do: "Check the selected item and roll ranges, then try again."

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <.dialog id="equipment-picker" open on_close={JS.push("close-equipment")} size="lg" light_dismiss>
        <:title>{@title}</:title>
        <div class="equipment-picker">
          <p :if={@error && !@editing} role="alert" class="warning">{@error}</p>
          <%= cond do %>
            <% @deleting -> %>
              <% uses = @workspace.uses[@deleting.id] %>
              <%= if uses do %>
                <p>
                  <strong>{@deleting.item.name} {@deleting.label}</strong>
                  is equipped on {uses} {if uses == 1, do: "build", else: "builds"}.
                  Unequip it from every set and keep it as a spare? You can then remove it from your collection.
                </p>
              <% else %>
                <p>Remove <strong>{@deleting.item.name} {@deleting.label}</strong> from your private collection?</p>
              <% end %>
              <div class="form-actions">
                <button
                  id="cancel-remove"
                  class="btn"
                  type="button"
                  phx-click="back"
                  phx-target={@myself}
                  phx-mounted={JS.focus()}
                >Cancel</button>
                <button
                  :if={uses}
                  class="btn primary"
                  type="button"
                  phx-click="release"
                  phx-value-id={@deleting.id}
                  id="release-owned"
                  phx-target={@myself}
                >Unequip everywhere</button>
                <button
                  :if={is_nil(uses)}
                  class="btn danger"
                  id="delete-owned"
                  type="button"
                  phx-click="delete"
                  phx-value-id={@deleting.id}
                  phx-target={@myself}
                >Remove item</button>
              </div>
            <% @editing -> %>
              <% details = @editing.details %>
              <div class="selection" tabindex="-1" id="selected-item" phx-mounted={JS.focus()}>
                <span class="gear-art"><img src={@editing.item.icon} alt="" /></span>
                <div>
                  <h3>{@editing.item.name}</h3>
                  <p>{@editing.item.detail}</p>
                  <p :if={details.requirements.level}>
                    Requires level {details.requirements.level}<span
                      :for={key <- [:str, :dex, :int]}
                      :if={(details.requirements[key] || 0) > 0}
                    > · {details.requirements[key]} {String.upcase(to_string(key))}</span>
                  </p>
                  <p :if={not is_map_key(details.requirements, :str)}>Requirements incomplete</p>
                </div>
              </div>
              <p :if={map_size(@editing.excluded) > 0} class="warning" id="excluded-measurements">
                These saved values fall outside the verified rolls and are excluded from calculations. {Results.roll_summary(
                  @editing.excluded
                )}. Saving this item replaces them with the values below.
              </p>
              <details :if={details.weapon} class="paste" id="weapon-paste">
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
                  <ul :if={details.effects != []} class="effects">
                    <li :for={effect <- details.effects}>
                      {effect}<small :if={effect in details.outside}> · Not calculated in item totals</small>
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
                      min={max(details.requirements.level || 1, 1)}
                      max="100"
                      step="1"
                      autocomplete="off"
                      phx-debounce="240"
                    />
                  </div>
                  <section :if={details.weapon} class="damage" id="weapon-ranges">
                    <h3>Weapon damage</h3>
                    <p class="hint">
                      Enter every range shown on the weapon. Omit absent types. Leave all blank if unknown.
                    </p>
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
                        :for={{key, label, range} <- details.bonuses}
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
                <section id="equipment-preview" aria-live="polite">
                  <h3>If equipped</h3>
                  <Results.changes :for={change <- @changes} change={change} weights={@weights} />
                </section>
                <div class="form-actions">
                  <p :if={@error} id="equipment-error" class="warning" role="alert">
                    <strong :if={@invalid_range}>{String.capitalize(@invalid_range)} damage · </strong>{@error}
                  </p>
                  <button type="button" class="btn" id="item-back" phx-click="back" phx-target={@myself}>Back</button>
                  <button
                    :if={is_nil(@editing.id)}
                    class="btn soft"
                    name="intent"
                    value="spare"
                    id="save-spare"
                    type="submit"
                  >Keep as spare</button>
                  <button type="submit" class="btn primary" id="save-equipment" phx-disable-with="Saving…">Save and equip</button>
                </div>
              </.form>
            <% true -> %>
              <.form for={%{}} id="find-equipment" phx-change="find" phx-submit="find" phx-target={@myself}>
                <.input
                  type="search"
                  name="query"
                  id="equipment-query"
                  value={@query}
                  label="Find or add equipment"
                  placeholder="Search my items, bases or uniques"
                  autocomplete="off"
                  maxlength="80"
                  phx-debounce="160"
                  autofocus
                  phx-mounted={JS.focus()}
                />
              </.form>
              <div :if={@owned != []}>
                <h3>My collection</h3>
                <ul class="results owned">
                  <li :for={entry <- Enum.take(@owned, @limit)} id={"owned-#{entry.id}"}>
                    <button
                      class="pick"
                      type="button"
                      phx-target={@myself}
                      phx-click="edit"
                      phx-value-id={entry.id}
                    >
                      <span class="gear-art"><img src={entry.item.icon} alt="" /></span>
                      <span>
                        <strong>{entry.item.name}</strong>
                        <small :if={entry.label != ""}>{entry.label}</small>
                        <small :if={@selected == entry.id}>Equipped</small>
                      </span>
                      <span>{if @selected == entry.id, do: "Edit", else: "Review"}</span>
                    </button>
                    <%= if @selected == entry.id do %>
                      <button type="button" class="btn soft" phx-click="unequip" id="unequip" phx-target={@myself}>Unequip</button>
                    <% else %>
                      <button
                        type="button"
                        class="btn ghost icon-only"
                        aria-label={String.trim("Remove #{entry.item.name} #{entry.label}")}
                        phx-click="remove"
                        phx-value-id={entry.id}
                        phx-target={@myself}
                      >
                        <span class="icon fa-light-trash-can" aria-hidden="true" />
                      </button>
                    <% end %>
                  </li>
                </ul>
                <button
                  :if={length(@owned) > @limit}
                  class="btn soft"
                  phx-click="more-owned"
                  phx-target={@myself}
                  type="button"
                >More from my collection</button>
              </div>
              <h3 id={"catalogue-page-#{@offset}"} tabindex="-1" phx-mounted={if @page_focus, do: JS.focus()}>
                Add to my collection
              </h3>
              <p :if={@page.total == 0}>No matching items for this slot.</p>
              <ul class="results" id="equipment-results">
                <li :for={item <- @page.items}>
                  <button type="button" class="pick" phx-click="new" phx-value-id={item.id} phx-target={@myself}>
                    <span class="gear-art"><img src={item.icon} loading="lazy" alt="" /></span>
                    <span><strong>{item.name}</strong><small>{item.detail}</small></span>
                    <span class="icon fa-light-plus" aria-hidden="true" />
                  </button>
                </li>
              </ul>
              <div :if={@offset > 0 or @page.total > length(@page.items)} class="pages">
                <button
                  type="button"
                  class="btn"
                  phx-click="page"
                  phx-value-direction="previous"
                  phx-target={@myself}
                  disabled={@offset == 0}
                >Previous</button>
                <span>{@offset + 1}–{@offset + length(@page.items)} of {@page.total}</span>
                <button
                  type="button"
                  class="btn"
                  phx-click="page"
                  phx-value-direction="next"
                  phx-target={@myself}
                  disabled={@offset + length(@page.items) == @page.total}
                >Next</button>
              </div>
          <% end %>
        </div>
      </.dialog>
    </div>
    """
  end
end
