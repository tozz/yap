defmodule YapWeb.PlannerComponents do
  use YapWeb, :html

  # HTML patterns count Unicode code points. maxlength counts UTF-16 units
  # and truncates names with emoji before they reach the planner.
  def name_pattern, do: ~S|(?=.*[^\p{White_Space}\uFEFF\u180E]).{1,60}|

  def skills(assigns) do
    ~H"""
    <section class="skill-loadout" id="skills-view" aria-labelledby="skills-heading" hidden>
      <header class="toolbar">
        <h2 id="skills-heading">Skills</h2>
        <span id="skill-count"></span>
        <button id="add-skill" class="btn soft" type="button" aria-haspopup="dialog" hidden>
          <span class="icon fa-light-plus" aria-hidden="true" /> Add skill
        </button>
      </header>
      <div id="skill-scroll" class="scroll">
        <div class="setup">
          <p id="skill-status" role="status"></p>
          <button id="retry-gems" class="btn" type="button" hidden>Retry</button>
          <section id="skill-start" class="start" hidden>
            <h3>Choose your first skill</h3>
            <p id="skill-start-hint"></p>
            <ul id="starter-gems"></ul>
            <button id="browse-gems" type="button" class="btn soft" aria-haspopup="dialog">
              <span class="icon fa-light-magnifying-glass" aria-hidden="true" /> Browse all gems
            </button>
          </section>
          <ol id="skill-rows" aria-label="Skill gems"></ol>
          <p id="gem-version"></p>
        </div>
      </div>
    </section>
    """
  end

  def gem_picker(assigns) do
    ~H"""
    <.dialog id="gem-picker" size="md">
      <:title>Choose a gem</:title>
      <div class="gem-browser">
        <div id="gem-search">
          <.input
            type="search"
            name="gem-query"
            value=""
            placeholder="Search names, tags or effects"
            aria-label="Search names, tags or effects"
            autocomplete="off"
            role="combobox"
            aria-expanded="true"
            aria-autocomplete="list"
            aria-controls="gem-results"
          />
          <div class="filters" role="group" aria-label="Gem type">
            <button
              :for={
                {id, label} <- [
                  {"all", "All"},
                  {"skill", "Skill"},
                  {"spirit", "Spirit"},
                  {"recommended", "Suggested"},
                  {"lineage", "Lineage"}
                ]
              }
              type="button"
              id={"filter-#{id}"}
              aria-pressed="false"
            >{label}</button>
            <span id="gem-count" role="status"></span>
          </div>
        </div>
        <div id="gem-options" class="options">
          <ul id="gem-results" role="listbox" aria-label="Available gems"></ul>
          <p id="gem-empty" hidden>No gems match. Try another name, tag or effect.</p>
        </div>
        <section id="gem-preview" aria-label="Gem details"></section>
      </div>
      <:footer>
        <button type="button" class="btn" id="remove-support" hidden>Remove support</button>
        <button type="button" class="btn" id="cancel-gem" phx-click={close_dialog("gem-picker")}>Cancel</button>
        <button type="button" class="btn primary" id="choose-gem">Add skill</button>
      </:footer>
    </.dialog>
    """
  end

  attr :shared, :boolean, required: true

  def notes(assigns) do
    ~H"""
    <section class="build-notes" id="notes-view" aria-labelledby="notes-heading" hidden>
      <header class="toolbar">
        <h2 id="notes-heading">Notes</h2>
        <p :if={!@shared} id="notes-hint"></p>
      </header>
      <div class="scroll" tabindex={@shared && "0"}>
        <div class="guide">
          <section id="notes-overview" aria-labelledby="overview-heading">
            <h3 id="overview-heading">Build overview</h3>
            <%= if @shared do %>
              <p class="prose" id="overview-text"></p>
            <% else %>
              <.input
                type="textarea"
                name="overview-text"
                aria-labelledby="overview-heading"
                placeholder="How does this build work? Which skills or passives make it come together?"
                autocomplete="off"
                rows="4"
                description=""
                value=""
              />
            <% end %>
          </section>
          <ol id="milestone-notes" aria-label="Milestone notes"></ol>
          <p id="notes-empty" hidden>
            <%= if @shared do %>
              No notes were included with this build.
            <% else %>
              Add a milestone below to write instructions for that stage.
            <% end %>
          </p>
        </div>
      </div>
      <template id="milestone-note-template">
        <li>
          <div class="heading">
            <h3></h3>
            <span class="summary"></span>
          </div>
          <%= if @shared do %>
            <p class="prose"></p>
          <% else %>
            <.input
              type="textarea"
              name="milestone-note"
              placeholder="What should change at this stage?"
              autocomplete="off"
              rows="2"
              description=""
              value=""
            />
          <% end %>
        </li>
      </template>
    </section>
    """
  end

  def export_dialog(assigns) do
    ~H"""
    <.dialog id="export-dialog" size="sm">
      <:title>Export build</:title>
      <div class="build-export">
        <div>
          <strong id="export-name"></strong>
          <p id="export-version"></p>
        </div>
        <div id="export-snapshots" hidden>
          <.input type="select" name="export-snapshot" value={nil} label="Snapshot to export" options={[]} />
        </div>
        <p id="export-summary" role="status"></p>
        <div id="export-notes-option" hidden>
          <.input
            type="checkbox"
            name="export-notes"
            checked={false}
            label="Include notes"
            description=""
            autocomplete="off"
          />
        </div>
        <p id="export-error" role="alert"></p>
        <p id="export-warning" role="status" hidden></p>
        <details id="export-tips" hidden>
          <summary>Choices to make in-game</summary>
          <p>Look for in-game tips and make these choices manually.</p>
          <ul id="export-list"></ul>
        </details>
        <p class="hint">
          Save this file in Path of Exile 2’s <strong>BuildPlanner</strong>
          folder.
          <a href="https://www.pathofexile.com/developer/docs/game#buildplanner" target="_blank" rel="noopener noreferrer">
            Installation guide
          </a>
        </p>
      </div>
      <:footer>
        <button class="btn" type="button" phx-click={close_dialog("export-dialog")}>Close</button>
        <a id="export-download" class="btn primary" download hidden>Download .build</a>
      </:footer>
    </.dialog>
    """
  end

  attr :shared, :boolean, required: true
  attr :account, :boolean, required: true

  def sharing(assigns) do
    ~H"""
    <.dialog id="share-dialog" size="sm">
      <:title>{if @shared, do: "Save a copy", else: "Share build"}</:title>
      <div class="build-sharing">
        <div>
          <strong id="share-name"></strong>
          <p id="share-summary"></p>
        </div>
        <%= if @shared do %>
          <p>
            Save the full build and its milestones {if @account, do: "to your account", else: "on this device"}. You can edit your copy without changing the original.
          </p>
        <% else %>
          <div id="share-notes-option" hidden>
            <.input
              type="checkbox"
              name="share-notes"
              checked={false}
              label="Include notes"
              description=""
              autocomplete="off"
            />
          </div>
          <p id="share-privacy"></p>
          <div id="share-result" hidden>
            <.input type="url" name="share-url" value="" label="Read-only link" readonly autocomplete="off" />
          </div>
        <% end %>
        <p id="share-message" role="status"></p>
        <p id="share-error" role="alert"></p>
      </div>
      <:footer>
        <button class="btn" type="button" id="close-share" phx-click={close_dialog("share-dialog")}>Cancel</button>
        <%= if @shared do %>
          <button type="button" class="btn primary" id="save-shared">
            <span class="icon fa-light-copy" aria-hidden="true" /> Save a copy
          </button>
        <% else %>
          <button type="button" class="btn primary" id="publish-build">
            <span class="icon fa-light-link" aria-hidden="true" /> Create link
          </button>
          <button type="button" class="btn primary" id="copy-link" hidden>
            <span class="icon fa-light-copy" aria-hidden="true" /> Copy link
          </button>
        <% end %>
      </:footer>
    </.dialog>
    """
  end

  attr :shared, :boolean, required: true

  def milestones(assigns) do
    assigns = assign(assigns, :form, to_form(%{"title" => ""}, as: :milestone))

    ~H"""
    <section class="milestones" id="milestones" aria-label="Milestones" inert>
      <div class="summary">
        <span class="mode">Preview</span>
        <span id="map-points"></span>
      </div>
      <div class="browse" id="milestone-nav" hidden>
        <button id="previous-milestone" type="button" aria-label="Previous milestone" hidden>
          <span class="icon fa-light-chevron-left" aria-hidden="true" />
        </button>
        <button id="browse-milestones" type="button" popovertarget="milestone-picker">
          <span class="icon fa-light-bookmark" aria-hidden="true" />
          <span id="milestone-label"></span>
          <span class="icon fa-light-chevron-up" aria-hidden="true" />
        </button>
        <button id="next-milestone" type="button" aria-label="Next milestone" hidden>
          <span class="icon fa-light-chevron-right" aria-hidden="true" />
        </button>
      </div>
      <button :if={!@shared} id="add-milestone" type="button" aria-label="Add milestone">
        <span class="icon fa-light-plus" aria-hidden="true" /><span>Add<span class="suffix"> milestone</span></span>
      </button>
      <div class="actions" id="preview-actions" hidden>
        <button id="return-current" type="button">Back to build</button>
        <button
          :if={!@shared}
          id="use-milestone"
          type="button"
          title="Replace the current tree and skills. You can undo this."
        >
          Use milestone
        </button>
      </div>
      <div class="picker" id="milestone-picker" popover>
        <h2>Milestones</h2>
        <ol id="milestone-list"></ol>
        <.form :if={!@shared} for={@form} id="milestone-form" hidden>
          <.input
            field={@form[:title]}
            id="milestone-title"
            aria-label="Milestone title"
            pattern={name_pattern()}
            title="Enter a milestone title of 1 to 60 characters."
            required
            autocomplete="off"
          />
          <div class="form-actions">
            <button type="submit" aria-label="Save title" title="Save title">
              <span class="icon fa-light-check" aria-hidden="true" />
            </button>
            <button type="button" id="cancel-title" aria-label="Cancel rename" title="Cancel rename">
              <span class="icon fa-light-xmark" aria-hidden="true" />
            </button>
          </div>
        </.form>
      </div>
    </section>
    """
  end
end
