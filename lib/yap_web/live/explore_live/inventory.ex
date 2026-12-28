defmodule YapWeb.ExploreLive.Inventory do
  use YapWeb, :live_component

  alias Yap.{Explore, Trees}
  alias Yap.Calculations.Equipment
  alias Yap.Explore.Goals
  alias Yap.Gear.Picker
  alias YapWeb.ExploreLive.Results

  @impl true
  # Explore keeps a picker mounted across a version change only when its
  # inputs are identical. A removal always requires a fresh confirmation.
  def update(
        %{slot: slot, at: at, set: set} = assigns,
        %{assigns: %{slot: slot, at: at, set: set, deleting: nil}} = socket
      ) do
    {:ok, assign(socket, assigns)}
  end

  def update(assigns, socket) do
    ws = assigns.workspace
    {:ok, picker} = Picker.inventory(ws.plan["version"], ws.revision, ws.plan["gem_revision"])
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

  defp edit(socket, instance, item, data) do
    {:noreply, assign(socket, editing: %{id: instance, item: item, data: data}, error: nil)}
  end

  defp search(socket, query, offset) do
    s = socket.assigns

    page =
      Equipment.search(
        s.workspace.plan["version"],
        s.workspace.revision,
        s.slot,
        query,
        offset,
        s.workspace.plan["gem_revision"]
      )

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
              <.live_component
                module={YapWeb.EquipmentEditor}
                id="equipment-editor"
                entry={@editing}
                current_scope={@current_scope}
                workspace={@workspace}
                revision={@workspace.revision}
                at={@at}
                set={@set}
                slot={@slot}
                weights={@weights}
                stash={nil}
                back={JS.push("back", target: @myself)}
                submit_label="Save and equip"
              />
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
                    <span><strong>{item.name}</strong><small>{GameTips.item(item, item.detail)}</small></span>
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
