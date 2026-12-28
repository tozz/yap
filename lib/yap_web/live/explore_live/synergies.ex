defmodule YapWeb.ExploreLive.Synergies do
  use YapWeb, :live_component
  alias Yap.Explore
  alias Yap.Explore.Synergies
  alias Yap.Calculations.Synergies.{Recipes, Sequence}
  alias YapWeb.ExploreLive.Passives
  import YapWeb.ExploreLive.Results, only: [numeral: 1]
  embed_templates "synergies/*"

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if Map.has_key?(socket.assigns, :choices) do
      {:ok, socket}
    else
      settings = assigns.settings
      {:ok, refresh(socket, settings[:topic], settings[:scenario] || :packs, settings[:selected])}
    end
  end

  @impl true
  def handle_event("retry", _, %{assigns: %{retry: {topic, scenario, preferred}}} = socket) do
    {:noreply, refresh(socket, topic, scenario, preferred)}
  end

  def handle_event(_, _, %{assigns: %{selected: nil}} = socket), do: {:noreply, socket}

  def handle_event("topic", %{"topic" => value}, socket) do
    case Recipes.parse(value) do
      nil -> {:noreply, socket}
      topic -> {:noreply, refresh(socket, topic, socket.assigns.scenario, nil)}
    end
  end

  # On reconnect, redetect an automatic topic from the active set.
  # A manual selection is restored only from the reviewed catalogue.
  def handle_event("recover-topic", %{"topic" => value, "scenario" => encounter, "selected" => selected}, socket) do
    with {scenario, _} <- scenario(encounter),
         topic when not is_nil(topic) <- Recipes.parse(value) do
      case selected do
        "" ->
          {:noreply, refresh(socket, nil, scenario, nil)}

        id ->
          case Enum.find(Recipes.list(topic, scenario), &(to_string(&1.id) == id)) do
            nil -> {:noreply, socket}
            choice -> {:noreply, refresh(socket, topic, scenario, choice.id)}
          end
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("situation", %{"scenario" => value}, socket) do
    case scenario(value) do
      nil ->
        {:noreply, socket}

      {scenario, _} ->
        {:noreply, refresh(socket, socket.assigns.settings[:topic], scenario, socket.assigns.selected.id)}
    end
  end

  def handle_event("sequence", %{"id" => value}, socket) do
    case Enum.find(socket.assigns.choices, &(to_string(&1.id) == value)) do
      nil -> {:noreply, socket}
      choice -> {:noreply, select(socket, choice, true)}
    end
  end

  def handle_event("preview", %{"id" => value}, socket) do
    choice = socket.assigns.selected

    if choice && value == to_string(choice.id) && copyable?(choice) do
      name = "#{socket.assigns.workspace.plan["class"]} · #{choice.title}"
      ticket = Ecto.UUID.generate()
      {:noreply, assign(socket, ticket: ticket, copy_form: copy_form(ticket, name), error: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel", _, socket), do: {:noreply, assign(socket, ticket: nil, error: nil)}

  def handle_event("copy", %{"ticket" => ticket, "name" => name}, %{assigns: %{ticket: ticket} = s} = socket)
      when is_binary(ticket) and is_binary(name) do
    case Explore.copy_skills(s.current_scope, s.workspace, s.selected, name) do
      {:ok, id} ->
        {:noreply, socket |> assign(ticket: nil) |> redirect(to: ~p"/builds/#{id}")}

      {:error, :stale} ->
        send(self(), :stale_equipment)
        {:noreply, assign(socket, ticket: nil)}

      _ ->
        {:noreply,
         assign(socket,
           copy_form: copy_form(ticket, name),
           error: "Could not save this copy. Check the name and reload if the build changed."
         )}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply,
       assign(socket,
         copy_form: copy_form(ticket, name),
         error: "Could not confirm the save. Check your builds before trying again."
       )}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp scenario(value), do: Enum.find(Recipes.scenarios(), fn {id, _} -> value == to_string(id) end)

  defp copy_form(ticket, name), do: to_form(%{"ticket" => ticket, "name" => name}, as: nil)

  defp refresh(socket, topic, scenario, preferred) do
    socket =
      assign(socket, ticket: nil, error: nil, choices: [], selected: nil, topic: topic, scenario: scenario, retry: nil)

    check(socket, topic, scenario, preferred)
  end

  defp check(socket, topic, scenario, preferred) do
    s = socket.assigns

    case Explore.synergies(s.current_scope, s.workspace, s.at, s.set, topic, scenario) do
      {:ok, [first | _] = choices} ->
        choice = Enum.find(choices, first, &(&1.id == preferred))
        ctx = Passives.context(s.workspace, s.at)
        current = Passives.references(ctx, s.set, choice.revision)
        tips = Map.new(choices, &{&1.id, references(&1, current)})
        socket |> assign(choices: choices, topic: choice.topic, tips: tips) |> select(choice, not is_nil(topic))

      {:error, :stale} ->
        send(self(), :stale_equipment)
        socket

      {:error, :unmatched} ->
        assign(socket, error: "Review the unmatched items in your item rules before choosing a sequence.")

      _ ->
        assign(socket, error: "Could not check the skills for this snapshot. Try another snapshot or patch.")
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      assign(socket,
        error: "Could not load the saved build to check this sequence.",
        retry: {topic, scenario, preferred}
      )
  end

  # A blocked sequence can still mention a proposed skill in its title,
  # even when there were too few free skill rows to build a preview.
  defp references(%{preview: []} = choice, current) do
    recipe = Recipes.get(choice.topic, choice.scenario, choice.id)
    GameTips.with_gems(current, choice.revision, Sequence.keys(recipe))
  end

  defp references(choice, current) do
    keys = for step <- choice.preview, gem <- [step | step.supports], do: gem.id
    GameTips.with_gems(current, choice.revision, keys)
  end

  defp select(socket, choice, manual?) do
    # Remember a deliberate selection, but redetect the active skill
    # when only the encounter was chosen and the player switches sets.
    settings =
      cond do
        manual? -> %{topic: choice.topic, scenario: choice.scenario, selected: choice.id}
        choice.scenario == :packs -> %{}
        true -> %{scenario: choice.scenario}
      end

    if socket.assigns.settings != settings, do: send(self(), {:synergy_settings, settings})
    fallback = Enum.find(socket.assigns.choices, &(&1.id == choice.fallback))

    form =
      to_form(
        %{
          "topic" => to_string(choice.topic),
          "scenario" => to_string(choice.scenario),
          "selected" => to_string(settings[:selected])
        },
        as: nil
      )

    assign(socket,
      settings: settings,
      topic_form: form,
      selected: choice,
      fallback: fallback,
      references: socket.assigns.tips[choice.id],
      ticket: nil,
      error: nil
    )
  end

  defp copyable?(choice), do: choice.status != :blocked and Synergies.changed?(choice)
  defp label(:conditional), do: "Conditional"
  defp label(:blocked), do: "Blocked"
  defp label(:compatible), do: "Compatible"
  defp buttons(0), do: "Persistent companions"
  defp buttons(1), do: "1 button"
  defp buttons(n), do: "#{n} buttons"

  defp changes(choice) do
    sets = Enum.count(choice.preview, &(&1.before != nil and &1.set != &1.before))

    for {count, singular} <- [{choice.added, "new skill"}, {choice.sockets, "new link"}, {sets, "set change"}],
        count > 0 do
      if count == 1, do: "1 #{singular}", else: "#{count} #{singular}s"
    end
    |> Enum.join(" · ")
  end

  defp sets("all"), do: "All sets"
  defp sets(key), do: "Set " <> Enum.map_join(String.graphemes(key), " + ", &numeral/1)
  defp change(%{before: nil, set: set}), do: "Add · #{sets(set)}"
  defp change(%{before: before, set: set}) when before != set, do: "#{sets(before)} to #{sets(set)}"
  defp change(%{set: set}), do: "Update links · #{sets(set)}"
end
