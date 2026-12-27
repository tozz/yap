defmodule YapWeb.ExploreLive.ItemRules do
  @moduledoc """
  Shared catalogue search and named exclusion lists for Explore and a
  character draft. The parent owns the rules so every edit also invalidates
  any recommendations produced with the previous selection.
  """
  use YapWeb, :live_component
  alias Yap.Explore.{Availability, ExclusionList}
  alias Yap.Gear.Picker
  alias YapWeb.ExploreLive.Results

  embed_templates "item_rules/*"

  @page_size 6
  def action(%{"action" => "ssf"}), do: {:mode, :ssf}
  def action(%{"action" => "trade"}), do: {:mode, :trade}
  def action(%{"action" => "exclude", "item" => item}), do: {:exclude, item}
  def action(%{"action" => "require", "item" => item}), do: {:require, item}
  def action(%{"action" => "allow", "item" => item}), do: {:allow, item}
  def action(%{"action" => "apply", "list" => id}), do: {:apply, id}
  def action(%{"action" => "drop-unmatched"}), do: :drop_unmatched
  def action(_), do: :invalid

  @impl true
  def update(assigns, socket) do
    previous = socket.assigns[:rules]

    socket =
      socket
      |> assign(assigns)
      |> assign_new(:open, fn -> false end)
      |> assign_new(:query, fn -> "" end)
      |> assign_new(:kind, fn -> "unique" end)
      |> assign_new(:offset, fn -> 0 end)
      |> assign_new(:list_error, fn -> nil end)
      |> assign_new(:deleting, fn -> nil end)

    socket = if previous != assigns.rules, do: assign(socket, list_error: nil, deleting: nil), else: socket
    {:ok, refresh(socket)}
  end

  @impl true
  def handle_event("toggle", _, socket) do
    {:noreply, socket |> assign(open: not socket.assigns.open, deleting: nil, list_error: nil) |> refresh()}
  end

  def handle_event(_, _, %{assigns: %{open: false}} = socket), do: {:noreply, socket}

  def handle_event("search", %{"query" => query, "kind" => kind}, socket)
      when is_binary(query) and byte_size(query) <= 320 and kind in ["unique", "rare", "all"] do
    {:noreply, socket |> assign(query: query, kind: kind, offset: 0) |> matches()}
  end

  def handle_event("page", %{"dir" => dir}, socket) when dir in ["next", "prev"] do
    step = if dir == "next", do: @page_size, else: -@page_size
    offset = socket.assigns.offset + step

    if offset >= 0 and offset < socket.assigns.total do
      {:noreply, socket |> assign(offset: offset) |> matches()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("save-list", %{"name" => name}, socket) when is_binary(name) and byte_size(name) <= 256 do
    s = socket.assigns

    case ExclusionList.save(s.current_scope, picker(s), s.rules, name) do
      {:ok, _} -> {:noreply, socket |> assign(list_error: nil, deleting: nil) |> lists()}
      {:error, reason} -> {:noreply, assign(socket, list_error: message(reason))}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, list_failure(socket)}
  end

  def handle_event("ask-delete", %{"list" => id}, socket) when is_binary(id) and byte_size(id) == 36 do
    {:noreply, socket |> assign(deleting: id) |> lists()}
  end

  def handle_event("cancel-delete", _, socket), do: {:noreply, socket |> assign(deleting: nil) |> lists()}

  def handle_event("delete-list", %{"list" => id}, %{assigns: %{deleting: id}} = socket) when is_binary(id) do
    error =
      case ExclusionList.delete(socket.assigns.current_scope, id) do
        :ok -> nil
        {:error, reason} -> message(reason)
      end

    {:noreply, socket |> assign(list_error: error, deleting: nil) |> lists()}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, list_failure(socket)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp refresh(socket) do
    s = socket.assigns
    picker = picker(s)
    rules = s.rules

    applied =
      for {label, ids} <- [{"Required", rules.required}, {"Excluded", rules.excluded}],
          id <- Enum.sort_by(ids, &{picker.items[&1].summary.name, &1}) do
        Map.put(picker.items[id].summary, :label, label)
      end

    socket = assign(socket, summary: summary(applied), count: length(applied))

    if s.open do
      socket |> stream(:applied, applied, reset: true) |> matches() |> lists()
    else
      socket
    end
  end

  defp picker(s) do
    {:ok, picker} = Picker.fetch(s.version, s.revision)
    picker
  end

  defp matches(socket) do
    s = socket.assigns
    query = %{"query" => s.query, "slot" => nil, "kind" => s.kind, "offset" => s.offset}
    catalogue = picker(s)
    page = Picker.search(catalogue, query, fn entry, _ -> not String.starts_with?(entry.summary.id, "type:") end)

    matches =
      for item <- Enum.take(page.items, @page_size) do
        Map.put(item, :requirement, Availability.requirement(catalogue, item.id))
      end

    socket
    |> assign(total: page.total, last: s.offset + length(matches))
    |> stream(:matches, matches, reset: true)
  end

  defp lists(socket) do
    entries = ExclusionList.list(socket.assigns.current_scope)
    socket |> assign(list_count: length(entries)) |> stream(:lists, entries, reset: true)
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> list_failure(socket)
  end

  defp list_failure(socket) do
    socket
    |> assign(list_count: 0, deleting: nil, list_error: "Saved lists unavailable. Reopen Item rules to refresh them.")
    |> stream(:lists, [], reset: true)
  end

  defp summary([]), do: "All items allowed"
  defp summary([item]), do: "#{item.name} · #{item.label}"

  defp summary(items) do
    required = Enum.count(items, &(&1.label == "Required"))
    "#{required} required · #{length(items) - required} excluded"
  end

  def message(:list_name), do: "Give this list a name of up to 60 characters."
  def message(:duplicate_list), do: "You already have a list with that name. Choose a different name."
  def message(:missing_list), do: "This list is no longer available. Reopen Item rules to refresh your lists."
  def message(:item_slots), do: "These items need the same slot. Remove a requirement first."
  def message(:guide_only), do: "This slot is only available as a Gear target. You can exclude the item."
  def message(:unverified_item), do: "The requirements for this item are unverified. You can still exclude it."
  def message(:item_conflict), do: "An item cannot be required and excluded. Remove its current rule first."

  def message({:list_conflict, [name]}), do: "To apply this list, remove the requirement for #{name}."
  def message({:list_conflict, names}), do: "To apply this list, remove the requirements for #{Enum.join(names, ", ")}."

  def message(:excluded_item), do: "An excluded item is equipped. Change your equipment or allow it in Item rules."

  def message(:required_item),
    do: "Every required item must be usable on the selected set. Check the equipped items and saved level in Equipment."

  def message(:unmatched), do: "Review unmatched items in Item rules before searching again."
  def message(:drop_only), do: "This SSF preview needs an item you don’t own. Add it to your collection first."
  def message({:unmatched, names}), do: "List not applied. No exact match for " <> Enum.join(names, ", ") <> "."
  def message(_), do: "Could not save these item rules. Check the selection and try again."
end
