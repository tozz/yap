defmodule YapWeb.ExploreLive.Inventory do
  use YapWeb, :live_component

  alias Yap.{Explore, Gear, Trees}
  alias Yap.Calculations.Equipment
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

    owned =
      for {id, entry} <- ws.items,
          item = Equipment.catalogue_item(picker, entry["item"]),
          assigns.slot in item.slots do
        rolls =
          entry["rolls"]
          |> Enum.sort()
          |> Enum.map_join(" · ", fn {key, amount} ->
            "#{amount} #{String.replace(key, "_", " ")}"
          end)

        label = [item.summary[:variant], entry["label"], rolls] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")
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

  def handle_event(event, %{"equipment" => fields} = params, %{assigns: %{editing: %{id: id, item: item}}} = socket)
      when is_map(fields) and event in ["save", "compare"] do
    s = socket.assigns

    raw = %{
      "item" => item.id,
      "label" => fields["label"],
      "rolls" => rolls(Map.get(fields, "rolls", %{})),
      "required_level" => fields["required_level"]
    }

    case {event, params["intent"]} do
      {"compare", _} -> {:noreply, preview(socket, raw)}
      {"save", "spare"} when is_nil(id) -> change(socket, {:spare, nil, raw, s.slot, s.at, s.set})
      {"save", _} -> change(socket, {:save, id, raw, s.slot, s.at, s.set})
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

  defp edit(socket, instance, item, data) do
    {:ok, gear} = Gear.fetch(socket.assigns.workspace.revision)
    {:ok, details} = Equipment.describe(gear, item.id)
    form = to_form(data, as: :equipment)
    editing = %{id: instance, item: item, details: details, form: form}
    raw = Map.merge(%{"item" => item.id, "label" => "", "rolls" => %{}}, data)
    {:noreply, socket |> assign(editing: editing, error: nil) |> preview(raw)}
  end

  defp preview(socket, raw) do
    s = socket.assigns
    action = {:save, s.editing.id, raw, s.slot, s.at, s.set}

    case Explore.preview(s.current_scope, s.workspace, action) do
      {:ok, changes} ->
        assign(socket, changes: changes, error: nil, editing: %{s.editing | form: to_form(raw, as: :equipment)})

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
          <p :if={@error} role="alert" class="warning">{@error}</p>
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
              <.form for={@editing.form} id="owned-item" phx-submit="save" phx-change="compare" phx-target={@myself}>
                <div class="fields">
                  <ul :if={details.effects != []} class="effects">
                    <li :for={effect <- details.effects}>
                      {effect}<small :if={effect in details.outside}> · Not calculated</small>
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
