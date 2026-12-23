defmodule YapWeb.DevLive.UI do
  use YapWeb, :live_view

  @palettes ~w(default bright rudimentary shoelace)
  @projects [
    %{id: 1, name: "Website refresh", owner: "Alex Morgan", status: "active", tasks: 24},
    %{id: 2, name: "Customer research", owner: "Sam Lee", status: "active", tasks: 12},
    %{id: 3, name: "Launch checklist", owner: "Jordan Kim", status: "archived", tasks: 36},
    %{id: 4, name: "Mobile onboarding", owner: "Taylor Quinn", status: "active", tasks: 18},
    %{id: 5, name: "Brand guidelines", owner: "Alex Morgan", status: "archived", tasks: 9},
    %{id: 6, name: "Support playbook", owner: "Sam Lee", status: "active", tasks: 15}
  ]
  @page_size 3

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "UI lab",
       palettes: Enum.map(@palettes, &{String.capitalize(&1), &1}),
       form: to_form(%{"name" => "Alex Morgan", "bio" => "Building thoughtful products."}, as: :preview)
     )
     |> preview_projects("all", 1)}
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) when filter in ~w(all active archived) do
    {:noreply, preview_projects(socket, filter, 1)}
  end

  def handle_event("page", %{"page" => page}, socket) do
    case Integer.parse(page) do
      {number, ""} when number >= 1 and number <= socket.assigns.page_count ->
        {:noreply, preview_projects(socket, socket.assigns.filter, number)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("flash", %{"kind" => "info"}, socket) do
    {:noreply, socket |> clear_flash() |> put_flash(:info, "Your changes have been saved. This is a preview.")}
  end

  def handle_event("flash", %{"kind" => "error"}, socket) do
    {:noreply, socket |> clear_flash() |> put_flash(:error, "We couldn't save your changes. This is a preview.")}
  end

  def handle_event("save_preview", %{"preview" => params}, socket) do
    {:noreply,
     socket
     |> assign(:form, to_form(Map.take(params, ["name", "bio"]), as: :preview))
     |> clear_flash()
     |> put_flash(:info, "Preview saved for this visit. No account details were changed.")}
  end

  defp preview_projects(socket, filter, page) do
    projects = Enum.filter(@projects, &(filter == "all" or &1.status == filter))
    total = length(projects)

    socket
    |> assign(
      filter: filter,
      page: page,
      page_count: ceil(total / @page_size),
      total: total,
      first: (page - 1) * @page_size + 1,
      last: min(page * @page_size, total)
    )
    |> stream(:projects, Enum.slice(projects, (page - 1) * @page_size, @page_size), reset: true)
  end
end
