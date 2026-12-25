defmodule YapWeb.PlannerComponents do
  use YapWeb, :html

  # HTML patterns count Unicode code points. maxlength counts UTF-16 units
  # and truncates names with emoji before they reach the planner.
  def name_pattern, do: ~S|(?=.*[^\p{White_Space}\uFEFF\u180E]).{1,60}|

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
        <button :if={!@shared} id="use-milestone" type="button" title="Replace the current tree. You can undo this.">
          Use this tree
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
