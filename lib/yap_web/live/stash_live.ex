defmodule YapWeb.StashLive do
  use YapWeb, :live_view

  alias Yap.Stash
  alias Yap.Stash.Paste
  alias YapWeb.ExploreLive.Results

  @page_size 30
  @slots [
    {"Main hand", "main1"},
    {"Off hand", "off1"},
    {"Helmet", "helmet"},
    {"Body armour", "body"},
    {"Gloves", "gloves"},
    {"Boots", "boots"},
    {"Amulet", "amulet"},
    {"Ring", "ring1"},
    {"Belt", "belt"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Yap.Stash.Season.subscribe(socket.assigns.current_scope)
      Yap.Trees.subscribe()
    end

    {:ok, assign(socket, page_title: "My stash", slots: @slots, paste_form: to_form(%{"text" => ""}, as: :equipment))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    selection =
      case params do
        %{"stash" => id} -> id
        %{"build" => id} -> {:build, id}
        _ -> :active
      end

    case Stash.open(socket.assigns.current_scope, selection) do
      {:ok, inventory} ->
        build = params["build"]
        pin = Enum.find(inventory.catalogues, &(&1.revision == params["gear"]))
        origin = if Map.has_key?(inventory.builds, build), do: build

        {:noreply,
         socket
         |> close()
         |> assign(origin: origin, preferred: pin && pin.revision, filters: Stash.filters(), offset: 0, selected: nil)
         |> list(inventory)}

      {:error, _} ->
        {:noreply, unavailable(socket)}
    end
  end

  defp unavailable(socket) do
    socket
    |> put_flash(:error, "This stash is no longer available. Review your active stash.")
    |> redirect(to: ~p"/stash")
  end

  @impl true
  def handle_event("close", _, socket), do: {:noreply, dismiss(socket)}

  def handle_event("back", _, %{assigns: %{modal: :new, variants: [_ | _]}} = socket) do
    {:noreply, assign(socket, modal: :variants, entry: nil)}
  end

  def handle_event("back", _, %{assigns: %{modal: modal}} = socket) when modal in [:new, :variants] do
    {:noreply, refresh_picker(socket)}
  end

  def handle_event("back", _, socket), do: {:noreply, dismiss(socket)}

  def handle_event("find", %{"catalogue" => fields}, %{assigns: %{modal: :find}} = socket) when is_map(fields) do
    pin = Enum.find(socket.assigns.catalogues, &(&1.revision == fields["gear"]))

    if pin && valid_query?(fields["query"]) && valid_slot?(fields["slot"]) do
      {:noreply, search(socket, pin, fields["query"], fields["slot"], 0)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("results", %{"dir" => dir}, %{assigns: %{modal: :find} = s} = socket) when dir in ~w(next prev) do
    offset = move(s.start, dir, s.page.total)
    params = s.catalogue_form.params
    {:noreply, search(socket, s.pin, params["query"], params["slot"], offset)}
  end

  def handle_event("choose", %{"id" => id}, %{assigns: %{modal: :find}} = socket) do
    case Enum.find(socket.assigns.page.items, &(&1.id == id)) do
      nil -> {:noreply, socket}
      item -> {:noreply, assign(socket, entry: %{id: nil, item: item, data: %{}}, modal: :new, error: nil)}
    end
  end

  def handle_event("choose", %{"id" => id}, %{assigns: %{modal: :variants}} = socket) do
    case Enum.find(socket.assigns.variants, &(&1.item.id == id)) do
      nil -> {:noreply, socket}
      entry -> {:noreply, assign(socket, entry: entry, modal: :new)}
    end
  end

  def handle_event("paste", %{"equipment" => %{"text" => text}}, %{assigns: %{modal: :find}} = socket) do
    {:noreply, review_paste(socket, text)}
  end

  # A paste may cross a season switch or catalogue refresh. Resolve the
  # destination on the server and only accept the one the player saw.
  def handle_event(
        "paste-item",
        %{"stash" => stash, "gear" => revision, "equipment" => %{"text" => text}},
        %{assigns: %{modal: modal}} = socket
      )
      when modal in [nil, :find] and is_binary(text) do
    picker = if modal == :find, do: socket, else: open_picker(socket)

    case picker.assigns do
      %{modal: :find, pin: %{revision: ^revision, stash_id: ^stash}} ->
        {:noreply, review_paste(picker, text)}

      _ ->
        socket = if is_nil(modal), do: close(picker), else: picker

        {:noreply,
         put_flash(socket, :error, "The stash or Gear version changed. Check the destination and paste again.")}
    end
  end

  def handle_event("confirm", %{"id" => id}, %{assigns: %{modal: op, selected: %{id: id} = row}} = socket)
      when op in [:release, :delete] do
    case Stash.change(socket.assigns.current_scope, row.pin, {op, id}) do
      {:ok, _} ->
        message = if op == :release, do: "Item unequipped from all builds.", else: "Item removed from your stash."
        {:noreply, socket |> close() |> put_flash(:info, message) |> refresh()}

      {:error, reason} ->
        {:noreply, failed(socket, reason)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, assign(socket, error: "Could not save your change. Try again.")}
  end

  def handle_event(_, _, %{assigns: %{modal: modal}} = socket) when not is_nil(modal), do: {:noreply, socket}

  def handle_event("switch", %{"stash" => id}, socket) do
    if Enum.any?(socket.assigns.seasons, &(&1.id == id)) do
      {:noreply, push_patch(socket, to: ~p"/stash?#{[stash: id]}")}
    else
      {:noreply, socket}
    end
  end

  def handle_event("manage", _, socket), do: {:noreply, assign(socket, :modal, :manage)}

  def handle_event("filter", %{"filter" => params}, socket) when is_map(params) do
    filters = Map.merge(Stash.filters(), Map.take(params, Map.keys(Stash.filters())))

    if valid_query?(filters["query"]) and valid_slot?(filters["slot"]) and filters["kind"] in ["", "base", "unique"] and
         filters["status"] in ["", "equipped", "spare", "missing", "stored"] and
         (filters["gear"] == "" or Enum.any?(socket.assigns.catalogues, &(&1.revision == filters["gear"]))) do
      {:noreply, refresh(assign(socket, filters: filters, offset: 0))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("clear", _, socket), do: {:noreply, refresh(assign(socket, filters: Stash.filters(), offset: 0))}

  def handle_event("page", %{"dir" => dir}, socket) when dir in ~w(next prev) do
    s = socket.assigns
    {:noreply, refresh(assign(socket, offset: move(s.offset, dir, s.count), selected: nil))}
  end

  def handle_event("select", %{"id" => id}, socket) when is_binary(id) do
    {:noreply, refresh(socket, id)}
  end

  def handle_event("add", _, socket), do: {:noreply, open_picker(socket)}

  def handle_event(action, %{"id" => id}, %{assigns: %{selected: %{id: id} = row}} = socket)
      when action in ~w(edit duplicate) do
    {modal, instance} = if action == "edit", do: {:edit, id}, else: {:duplicate, nil}
    entry = %{id: instance, item: row.item, data: row.data}

    {:noreply, assign(socket, modal: modal, entry: entry, pin: row.pin)}
  end

  def handle_event("remove", %{"id" => id}, %{assigns: %{selected: %{id: id} = row}} = socket) do
    {:noreply, assign(socket, :modal, if(row.used == [], do: :delete, else: :release))}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_info({kind, _}, socket) when kind in [:gear_icons, :gem_icons], do: {:noreply, socket}

  def handle_info(event, %{assigns: %{modal: nil}} = socket) when event in [:stash_changed, :trees_changed] do
    {:noreply, refresh(socket)}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, put_flash(socket, :error, "Couldn’t refresh your equipment. Reload the stash to try again.")}
  end

  def handle_info(event, %{assigns: %{modal: :find}} = socket) when event in [:stash_changed, :trees_changed] do
    {:noreply, refresh_picker(socket)}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, assign(socket, reload_on_close: true)}
  end

  # A rename, archive or unrelated profile edit should not discard a draft.
  # Keep the original write guard when the copy or any of its uses changed.
  def handle_info(:stash_changed, %{assigns: %{modal: modal} = s} = socket)
      when modal in [:edit, :duplicate, :new, :variants] do
    socket =
      case current(socket) do
        {:ok, inventory} when inventory.stash.id == s.pin.stash_id ->
          assign(socket, stash: inventory.stash, pin: draft_pin(s, inventory) || s.pin)

        _ ->
          socket
      end

    {:noreply, assign(socket, reload_on_close: true)}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, assign(socket, reload_on_close: true)}
  end

  def handle_info(event, socket) when event in [:stash_changed, :trees_changed],
    do: {:noreply, assign(socket, reload_on_close: true)}

  def handle_info({:season_saved, stash, message}, socket) do
    # A transfer follows the original build into Standard. Only starting a
    # fresh season intentionally leaves the build's catalogue behind.
    s = socket.assigns

    params =
      cond do
        stash.id != s.stash.id and not stash.standard -> [stash: stash.id]
        s.origin -> [build: s.origin]
        s.preferred -> [stash: stash.id, gear: s.preferred]
        true -> [stash: stash.id]
      end

    {:noreply,
     socket
     |> close()
     |> put_flash(:info, message)
     |> push_patch(to: ~p"/stash?#{params}", replace: true)}
  end

  def handle_info({:stashed, revision, id}, socket) do
    case current(socket) do
      {:ok, inventory} ->
        row = Enum.find(inventory.rows, &(&1.id == id and &1.pin.revision == revision))
        filters = socket.assigns.filters
        filters = if row && Stash.filter([row], filters) == [], do: Stash.filters(), else: filters

        {:noreply,
         socket
         |> close()
         |> assign(filters: filters)
         |> put_flash(:info, "Item saved to your stash.")
         |> list(inventory, id)}

      {:error, _} ->
        {:noreply, unavailable(socket)}
    end
  end

  def handle_info(:stale_equipment, socket), do: {:noreply, failed(socket, :stale)}

  defp failed(socket, :stale) do
    socket
    |> close()
    |> put_flash(:error, "Your equipment changed elsewhere. Review the refreshed stash and try again.")
    |> refresh()
  end

  defp failed(socket, _), do: assign(socket, error: "Could not change this item. Reload your stash and try again.")

  defp close(socket), do: assign(socket, modal: nil, error: nil, entry: nil, page: nil, variants: nil)

  defp dismiss(%{assigns: %{reload_on_close: true}} = socket), do: socket |> close() |> refresh()
  defp dismiss(socket), do: close(socket)

  defp valid_slot?(slot), do: slot == "" or Enum.any?(@slots, &(elem(&1, 1) == slot))
  defp valid_query?(query), do: is_binary(query) and byte_size(query) <= 320 and String.valid?(query)

  defp draft_pin(%{modal: modal, pin: pin}, inventory) when modal in [:new, :variants] do
    # A new item has no previous copy. Preserve the build destination check.
    case Enum.find(inventory.catalogues, &(&1.revision == pin.revision and &1.count >= pin.count)) do
      nil -> nil
      current -> Map.merge(current, Map.take(pin, [:origin]))
    end
  end

  defp draft_pin(%{selected: selected}, inventory) do
    Enum.find_value(inventory.rows, fn row ->
      if row.id == selected.id and row.pin.revision == selected.pin.revision and
           row.data == selected.data and row.used == selected.used do
        row.pin
      end
    end)
  end

  defp open_picker(socket) do
    socket = refresh(socket)

    case socket.assigns.default_pin do
      nil -> socket
      pin -> socket |> assign(:modal, :find) |> search(pin, "", socket.assigns.filters["slot"], 0)
    end
  end

  defp review_paste(socket, text) do
    case Paste.read(socket.assigns.pin, text) do
      {:ok, entry} -> assign(socket, entry: entry, modal: :new, error: nil)
      {:choose, variants} -> assign(socket, variants: variants, modal: :variants, error: nil)
      {:error, reason} -> assign(socket, error: paste_error(reason))
    end
  end

  defp catalogue_items(nil, page), do: page.items
  defp catalogue_items(variants, _), do: Enum.map(variants, & &1.item)

  defp refresh_picker(socket) do
    s = socket.assigns
    params = s.catalogue_form.params
    socket = refresh(socket)
    revision = if s.pin[:origin], do: socket.assigns.preferred, else: s.pin.revision
    pin = Enum.find(socket.assigns.catalogues, &(&1.revision == revision))

    if pin && pin.stash_id == s.stash.id do
      # An inventory refresh is not a new search. Keep feedback for the
      # last paste while the catalogue used to interpret it is unchanged.
      {offset, error} =
        if pin.revision == s.pin.revision do
          {s.start, s.error}
        else
          {0, nil}
        end

      socket |> assign(modal: :find, entry: nil) |> search(pin, params["query"], params["slot"], offset, error)
    else
      close(socket)
    end
  end

  defp search(socket, pin, query, slot, offset, error \\ nil) do
    s = socket.assigns

    pin =
      if s.origin && s.filters["gear"] == "" && pin.revision == s.preferred do
        Map.put(pin, :origin, s.origin)
      else
        pin
      end

    result = Stash.search(pin, query, slot, offset)
    form = to_form(%{"query" => query, "slot" => slot, "gear" => pin.revision}, as: :catalogue)
    assign(socket, pin: pin, catalogue_form: form, start: offset, page: result, error: error, variants: nil)
  end

  defp refresh(socket, id \\ nil) do
    case current(socket) do
      {:ok, inventory} -> list(socket, inventory, id)
      {:error, _} -> unavailable(socket)
    end
  end

  defp current(%{assigns: s}) do
    # The build moves with a transfer, even when a different season is active.
    source = if s.origin, do: {:build, s.origin}, else: s.stash.id
    Stash.open(s.current_scope, source)
  end

  defp season_label(%{active: true, name: name}), do: "Active · #{name}"
  defp season_label(%{standard: true}), do: "Standard"
  defp season_label(stash), do: "Archived · #{stash.name}"

  defp list(socket, inventory, id \\ nil) do
    s = socket.assigns
    rows = Stash.filter(inventory.rows, s.filters)
    count = length(rows)
    index = id && Enum.find_index(rows, &(&1.id == id))
    offset = if index, do: page_start(index), else: min(s.offset, page_start(count - 1))
    page = Enum.slice(rows, offset, @page_size)
    target = id || (s.selected && s.selected.id)
    selected = Enum.find(page, List.first(page), &(&1.id == target))
    preferred = get_in(inventory.builds, [s.origin, :revision]) || s.preferred
    revision = if s.filters["gear"] == "", do: preferred, else: s.filters["gear"]
    catalogues = inventory.catalogues

    socket
    |> assign(
      stash: inventory.stash,
      seasons: inventory.seasons,
      preferred: preferred,
      default_pin: Enum.find(catalogues, List.first(catalogues), &(&1.revision == revision)),
      reload_on_close: false,
      switch_form: to_form(%{"stash" => inventory.stash.id}, as: nil),
      filter_form: to_form(s.filters, as: :filter),
      catalogues: inventory.catalogues,
      options: Enum.map(inventory.catalogues, &{&1.name, &1.revision}),
      count: count,
      total: length(inventory.rows),
      offset: offset,
      selected: selected,
      shown: length(page)
    )
    |> stream(:items, page, reset: true)
  end

  defp page_start(index), do: div(max(index, 0), @page_size) * @page_size
  defp move(offset, "next", total), do: min(offset + @page_size, page_start(total - 1))
  defp move(offset, "prev", _), do: max(offset - @page_size, 0)

  defp paste_error(:conflicting_totals), do: "The copied totals disagree. Paste one item or choose it below."
  defp paste_error(:level), do: "The required level doesn't match this Gear version. Check the version and item."
  defp paste_error(:unknown), do: "No exact match for this Gear version. Try another version or find the base below."
  defp paste_error(_), do: "Paste one English item including its rarity, name and base, or choose it below."

  defp title(:find), do: "Add item"
  defp title(:variants), do: "Choose an item variant"
  defp title(:new), do: "Review item"
  defp title(:duplicate), do: "Duplicate item"
  defp title(:edit), do: "Edit item"
  defp title(:release), do: "Unequip from every build?"
  defp title(:delete), do: "Remove item?"

  defp submit(:edit), do: "Save changes"
  defp submit(:duplicate), do: "Save new copy"
  defp submit(:new), do: "Add to stash"

  defp item_detail(row), do: Results.item_subtitle(row.item, row.data["required_level"] || row.requirements.level)

  defp measurements(row) do
    Results.item_details(%{}, Map.put(row.data, "label", nil))
  end

  defp assignments(row) do
    row.used
    |> Enum.group_by(&{&1.name, &1.build, &1.origin}, & &1.slot)
    |> Enum.sort()
    |> Enum.map(fn {{name, id, origin}, slots} ->
      labels = Enum.map(slots, &Results.full_slot_name/1)

      suffix =
        case origin do
          :previous -> ["Previous Gear version"]
          :hidden -> ["Set no longer available"]
          :current -> []
          {:milestone, _, _, title} -> [title]
        end

      %{name: name, slots: Enum.join(labels ++ suffix, ", "), path: build_link(id, origin, slots)}
    end)
  end

  defp build_link(_, origin, _) when origin in [:previous, :hidden], do: nil

  defp build_link(id, origin, slots) do
    set = Enum.find(~w(1 2 3), fn n -> ("main" <> n) in slots or ("off" <> n) in slots end)
    params = if set in ["2", "3"], do: [set: set], else: []

    params =
      case origin do
        {:milestone, sequence, index, _} -> [sequence: sequence, milestone: index] ++ params
        :current -> params
      end

    ~p"/builds/#{id}/explore?#{params}"
  end

  defp usage(%{active: [], used: [_ | _]}), do: "Stored only"

  defp usage(row) do
    case Enum.uniq_by(row.active, & &1.build) do
      [] -> "Spare"
      [one] -> one.name
      many -> "#{length(many)} builds"
    end
  end
end
