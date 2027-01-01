defmodule YapWeb.ExploreLive.Encounter do
  use YapWeb, :live_component

  alias Yap.Calculations.Interactions
  alias Yap.Explore
  alias Yap.Explore.CharacterPlan
  alias YapWeb.ExploreLive.FightReport

  @impl true
  # Both weapon sets run one sequence. Keep its edited assumptions,
  # refresh set-specific interactions and reject late events from the
  # previous form. Selecting a different proposal still mounts afresh.
  def update(
        %{source: %CharacterPlan{}, weapon_set: set} = assigns,
        %{assigns: %{weapon_set: prior} = previous} = socket
      )
      when set != prior do
    socket = socket |> assign(assigns) |> assign(:result, assigns.initial) |> next_form()

    cond do
      previous.stale ->
        {:ok, socket}

      previous.observations == %{} and previous.result.scenario == assigns.initial.scenario ->
        {:ok, assign(socket, :error, nil)}

      true ->
        params = Map.put(previous.observations, "scenario", to_string(previous.result.scenario))
        {:ok, change(socket, params)}
    end
  end

  def update(assigns, socket) do
    socket = assign(socket, assigns)

    {:ok,
     assign_new(socket, :result, fn -> assigns.initial end)
     |> assign_new(:error, fn -> nil end)
     |> assign_new(:stale, fn -> false end)
     |> assign_new(:generation, fn -> 0 end)
     |> assign_new(:observations, fn -> %{} end)
     |> assign_new(:reset, fn -> 0 end)}
  end

  @impl true
  def handle_event(_, _, %{assigns: %{stale: true}} = socket), do: {:noreply, socket}

  def handle_event("scenario", %{"key" => key}, socket) do
    if Enum.any?(Interactions.scenarios(), &(to_string(elem(&1, 0)) == key)) do
      {:noreply, change(next_form(socket), Map.put(values(socket), "scenario", key))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("observe", %{"generation" => token} = params, socket) do
    if token == to_string(socket.assigns.generation) do
      observe(socket, params)
    else
      {:noreply, socket}
    end
  end

  def handle_event("reset", _, socket) do
    socket = socket |> next_form() |> assign(:observations, %{}) |> update(:reset, &(&1 + 1))
    {:noreply, change(socket, %{"scenario" => to_string(socket.assigns.result.scenario)})}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp next_form(socket), do: update(socket, :generation, &(&1 + 1))

  defp observe(socket, params) do
    # The server decides which fields exist on this snapshot. Never
    # retain unknown values or let a stale form switch encounters.
    %{result: result} = socket.assigns

    case Enum.find(result.fields, &invalid?(&1, params)) do
      nil ->
        allowed = Map.take(params, Enum.map(result.fields, &to_string(&1.key)))
        {:noreply, change(socket, Map.merge(values(socket), allowed))}

      field ->
        {:noreply, assign(socket, error: "Use a whole number from #{field.min} to #{field.max} for #{field.label}.")}
    end
  end

  defp invalid?(field, params) do
    key = to_string(field.key)

    case Map.fetch(params, key) do
      :error ->
        false

      {:ok, ""} when is_nil(field.default) ->
        false

      {:ok, n} when is_binary(n) and byte_size(n) <= 8 ->
        not match?({v, ""} when v >= field.min and v <= field.max, Integer.parse(n))

      _ ->
        true
    end
  end

  defp values(socket) do
    r = socket.assigns.result

    socket.assigns.observations
    |> Map.merge(Map.new(r.fields, &{to_string(&1.key), to_string(&1.value)}))
    |> Map.put("scenario", to_string(r.scenario))
  end

  defp change(%{assigns: s} = socket, params) do
    outcome =
      case s.source do
        %CharacterPlan{} = preview -> CharacterPlan.encounter(s.current_scope, preview, params, s[:weapon_set] || "1")
        {ws, at, set} -> Explore.encounter(s.current_scope, ws, at, set, params)
      end

    case outcome do
      {:ok, %{} = projection} ->
        assign(socket, result: projection, observations: Map.delete(params, "scenario"), error: nil)

      {:error, :stale} ->
        message =
          case s.source do
            %CharacterPlan{} -> "Your equipment changed. Generate a fresh preview to update the check."
            _ -> "Your build or equipment changed. Reload Explore to check the latest setup."
          end

        assign(socket, stale: true, error: message)

      _ ->
        assign(socket, error: "This setup could not be checked. The previous figures are still shown.")
    end
  end

  defp gem_revision(%CharacterPlan{draft: draft}), do: draft.gem_revision
  defp gem_revision({ws, _, _}), do: GameTips.revision(ws)

  # A saved replay can cross both sets. Include the receiving gems for
  # this heading without changing which passives are active in Explore.
  defp replay_tips({ws, at, _}, %{assumptions: %{swap_ms: _}}, references) do
    keys = for row <- Explore.snapshot(ws, at)["skills"] || [], do: row["id"]
    GameTips.with_gems(references, GameTips.revision(ws), keys)
  end

  defp replay_tips(_, _, references), do: references

  @impl true
  def render(assigns) do
    ~H"""
    <div class="combat-check" id={@id}>
      <details id="combat-check" phx-mounted={JS.ignore_attributes("open")}>
        <summary>
          Combat check · {label(@result)}
          <span :if={!@stale && @result.fight} class="forecast" id="fight-summary">
            {GameTips.inline(FightReport.outcome(@result.fight.metric, @result.fight.normal), @references)} in 30 s
          </span>
        </summary>
        <div :if={!@stale} class="scenarios btn-group" role="group" aria-label="Encounter">
          <button
            :for={{key, text} <- Interactions.scenarios()}
            type="button"
            id={"combat-#{key}"}
            class="btn sm"
            phx-click="scenario"
            phx-target={@myself}
            phx-value-key={key}
            aria-pressed={to_string(@result.scenario == key)}
          >{text}</button>
        </div>
        <FightReport.report
          :if={!@stale && @result.fight}
          fight={@result.fight}
          references={replay_tips(@source, @result.fight, @references)}
          revision={gem_revision(@source)}
        />
        <p :if={!@stale && @result.scenario == :opening && @result.results == []}>
          Select packs or a boss to check the full sequence.
        </p>
        <.conditions :if={!@stale && !@result.fight} references={@references} result={@result} />
        <p :if={!@stale and is_struct(@source, CharacterPlan)}>
          This check uses the proposed gear. Saving equips only items from your collection.
        </p>
        <details :if={!@stale and @result.fields != []} id="combat-assumptions" phx-mounted={JS.ignore_attributes("open")}>
          <summary>
            <%= if is_nil(@result.fight) and Enum.any?(@result.fields, &match?(%{key: :follow_up, value: 0}, &1)) do %>
              Choose a follow-up
            <% else %>
              Adjust assumptions
            <% end %>
          </summary>
          <.form
            for={%{}}
            id={"combat-inputs-#{@result.scenario}-#{@reset}"}
            phx-change="observe"
            phx-submit="observe"
            phx-target={@myself}
            phx-auto-recover="ignore"
            autocomplete="off"
          >
            <div hidden>
              <.input type="hidden" id="combat-generation" name="generation" value={@generation} />
            </div>
            <%= for field <- @result.fields do %>
              <%= if field[:options] || field.key in [:ward, :perfect, :boss_contact, :parried, :open_curse] do %>
                <.input
                  type="select"
                  name={to_string(field.key)}
                  id={"combat-#{field.key}"}
                  label={field.label}
                  value={field.value}
                  options={field[:options] || options(field.key)}
                />
              <% else %>
                <.input
                  type="number"
                  id={"combat-#{field.key}"}
                  name={to_string(field.key)}
                  label={field.label}
                  value={field.value}
                  min={field.min}
                  max={field.max}
                  step="1"
                  required={not is_nil(field.default)}
                  phx-debounce="300"
                />
              <% end %>
            <% end %>
            <div class="form-actions">
              <button type="button" class="btn link sm" phx-click="reset" phx-target={@myself} id="combat-reset">
                Reset assumptions
              </button>
            </div>
          </.form>
        </details>
        <p :if={@error} class="problem" role="alert">{@error}</p>
        <%= if !@stale && @result.fight && @result.results != [] do %>
          <h3>Individual interactions</h3>
          <p>Each check below starts separately.</p>
          <.conditions references={@references} result={@result} />
        <% end %>
        <.results :if={!@stale} references={@references} result={@result} />
      </details>
    </div>
    """
  end

  defp options(:ward), do: [{"Off", 0}, {"Compare if available", 1}]
  defp options(_), do: [{"No", 0}, {"Yes", 1}]

  attr :result, :map, required: true
  attr :references, :map, required: true

  def preview(assigns) do
    ~H"""
    <div class="combat-check">
      <details id="sequence-combat" phx-mounted={JS.ignore_attributes("open")}>
        <summary>Combat check · {label(@result)}</summary>
        <.conditions result={@result} references={@references} />
        <details
          :if={Enum.any?(@result.fields, &(&1.key != :ward))}
          id="sequence-assumptions"
          phx-mounted={JS.ignore_attributes("open")}
        >
          <summary>Assumptions</summary>
          <p :for={f <- @result.fields} :if={f.key != :ward}>{f.label} · {f.value || "Unknown"}</p>
        </details>
        <.results result={@result} references={@references} />
      </details>
    </div>
    """
  end

  defp conditions(assigns) do
    ~H"""
    <p>
      {if @result.window == 0, do: "First action", else: "#{@result.window} seconds"} from a fresh start
      with full available Life and Mana and no resources built up in combat.
      <%= if @result.viper_rank do %>
        <span data-game-tip={@references["Viper Strike"]}>Viper Strike</span>
        uses rank {@result.viper_rank}.
        <span :if={length(@result.results) > 1}>Other skills start at rank {@result.rank} before support bonuses.</span>
      <% else %>
        Base gem rank {@result.rank} before support bonuses.
      <% end %>
    </p>
    <p :for={limit <- @result.limits}>{limit}</p>
    """
  end

  defp results(assigns) do
    ~H"""
    <div class="outcomes" aria-live="polite">
      <%= for r <- @result.results do %>
        <%= if r.lines == [] do %>
          <div class="unavailable" id={"check-#{r.key}"}>
            <strong>{GameTips.inline(r.title, @references)}</strong>
            <p>{GameTips.inline(r.summary, @references)}</p>
          </div>
        <% else %>
          <details id={"check-#{r.key}"} phx-mounted={JS.ignore_attributes("open")}>
            <summary>
              {GameTips.inline(r.title, @references)}<span class="value">{GameTips.inline(r.summary, @references)}</span>
            </summary>
            <p :for={line <- r.lines}>{GameTips.inline(line, @references)}</p>
          </details>
        <% end %>
      <% end %>
    </div>
    """
  end

  defp label(result), do: Keyword.fetch!(Interactions.scenarios(), result.scenario)
end
