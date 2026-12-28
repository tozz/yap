defmodule YapWeb.ExploreLive.RouteMap do
  @moduledoc "The shared interactive tree preview and its viewport controls."
  use YapWeb, :html

  def grant_tip(grants, "Grants Skill: " <> name) do
    case Enum.find(grants, &(&1.name == name)) do
      nil -> nil
      grant -> GameTips.lines([name, grant.description, Enum.map(grant.tabs, &[&1.name, &1.description])])
    end
  end

  def grant_tip(_, _), do: nil

  attr :grants, :list, required: true

  def grant_details(assigns) do
    ~H"""
    <div :for={grant <- @grants} class="grant">
      <p>{grant.description}</p>
      <div :for={tab <- grant.tabs} class="related">
        <strong data-game-tip={GameTips.lines([tab.name, tab.description])}>{tab.name}</strong>
        <p>{tab.description}</p>
      </div>
    </div>
    """
  end

  attr :class, :string, required: true
  attr :revision, :string, required: true
  attr :preview, :string, required: true

  def canvas(assigns) do
    ~H"""
    <div
      id="route-map"
      phx-hook="RouteMap"
      phx-update="ignore"
      class="map"
      data-revision={@revision}
      data-class={@class}
      data-preview={@preview}
    >
      <canvas aria-label="Passive tree. Choose a node to inspect it." />
      <p class="loading" role="status">Loading the passive tree…</p>
      <div class="tools">
        <button type="button" class="btn icon-only" aria-label="Zoom in" data-action="in">
          <span class="icon fa-light-plus" aria-hidden="true" />
        </button>
        <button type="button" class="btn icon-only" aria-label="Zoom out" data-action="out">
          <span class="icon fa-light-minus" aria-hidden="true" />
        </button>
        <button type="button" class="btn" aria-label="Fit route" data-action="fit">
          <span class="icon fa-light-crosshairs" aria-hidden="true" /><span class="caption">Fit route</span>
        </button>
        <button type="button" class="btn" aria-label="Show Ascendancy start" data-action="ascendancy" hidden>
          Ascendancy
        </button>
      </div>
      <output hidden />
    </div>
    """
  end
end
