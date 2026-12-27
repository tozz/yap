defmodule YapWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.
  """
  use Phoenix.Component
  use Gettext, backend: YapWeb.Gettext

  alias Phoenix.LiveView.JS

  @doc """
  Renders flash notices.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash kind={:info} phx-mounted={show("#flash")}>Welcome Back!</.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      class="phoenix-flash"
      {@rest}
    >
      <div class={[
        "content",
        @kind == :info && "info",
        @kind == :error && "error"
      ]}>
        <div>
          <p :if={@title} class="title">{@title}</p>
          <p class="message">{msg}</p>
        </div>
        <button type="button" class="close" aria-label={gettext("close")}>
          <span class="icon fa-light-circle-xmark" />
        </button>
      </div>
    </div>
    """
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, pass `type="file"` and `upload={@uploads.avatar}`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information. Hidden inputs are best written directly in templates.

  ## Examples

      <.input field={@form[:email]} type="email" />
      <.input name="my-input" errors={["oh no!"]} />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :description, :string, default: nil
  attr :value, :any
  attr :upload, :any, default: nil, doc: "LiveView upload configuration for file inputs"

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file hidden month number password
               search select tel text textarea time url week)

  attr :field, Phoenix.HTML.FormField, doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "sets the class attribute (should rarely be used)"

  attr :rest, :global, include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "file", upload: %Phoenix.LiveView.UploadConfig{}} = assigns) do
    assigns = assigns |> assign(:id, assigns.upload.ref) |> prepare_input()

    ~H"""
    <div class="form-element">
      <label :if={@label} class="label" for={@id}>{@label}</label>
      <.live_file_input
        upload={@upload}
        aria-invalid={@invalid? && "true"}
        aria-describedby={@described_by}
        class={@class}
        {@rest}
      />
      <p :if={@description} id={@description_id} class="description">{@description}</p>
      <div :if={@invalid?} id={@error_id} class="errors">
        <.error :for={msg <- @errors}>{msg}</.error>
      </div>
    </div>
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assigns
      |> assign_new(:checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)
      |> prepare_input()

    ~H"""
    <div class="form-element">
      <label class="label-wrapped" for={@id}>
        <input type="hidden" name={@name} value="false" disabled={@rest[:disabled]} />
        <input
          type="checkbox"
          id={@id}
          name={@name}
          value="true"
          checked={@checked}
          aria-invalid={@invalid? && "true"}
          aria-describedby={@described_by}
          class={@class}
          {@rest}
        />
        <span class="label">{@label}</span>
      </label>
      <p :if={@description} id={@description_id} class="description">{@description}</p>
      <div :if={@invalid?} id={@error_id} class="errors">
        <.error :for={msg <- @errors}>{msg}</.error>
      </div>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    assigns = prepare_input(assigns)

    ~H"""
    <div class="form-element">
      <label :if={@label} class="label" for={@id}>{@label}</label>
      <select
        id={@id}
        name={@name}
        class={@class}
        multiple={@multiple}
        aria-invalid={@invalid? && "true"}
        aria-describedby={@described_by}
        {@rest}
      >
        <option :if={@prompt} value="">{@prompt}</option>
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>
      <p :if={@description} id={@description_id} class="description">{@description}</p>
      <div :if={@invalid?} id={@error_id} class="errors">
        <.error :for={msg <- @errors}>{msg}</.error>
      </div>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    assigns = prepare_input(assigns)

    ~H"""
    <div class="form-element">
      <label :if={@label} class="label" for={@id}>{@label}</label>
      <textarea
        id={@id}
        name={@name}
        class={@class}
        aria-invalid={@invalid? && "true"}
        aria-describedby={@described_by}
        {@rest}
      >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      <p :if={@description} id={@description_id} class="description">{@description}</p>
      <div :if={@invalid?} id={@error_id} class="errors">
        <.error :for={msg <- @errors}>{msg}</.error>
      </div>
    </div>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    assigns = prepare_input(assigns)

    ~H"""
    <div class="form-element">
      <label :if={@label} class="label" for={@id}>{@label}</label>
      <input
        type={@type}
        name={@name}
        id={@id}
        value={Phoenix.HTML.Form.normalize_value(@type, @value)}
        aria-invalid={@invalid? && "true"}
        aria-describedby={@described_by}
        class={@class}
        {@rest}
      />
      <p :if={@description} id={@description_id} class="description">{@description}</p>
      <div :if={@invalid?} id={@error_id} class="errors">
        <.error :for={msg <- @errors}>{msg}</.error>
      </div>
    </div>
    """
  end

  defp prepare_input(assigns) do
    # Without an id the label has no `for` target and the description/error
    # elements cannot be referenced, so derive one from the input name the same
    # way Phoenix does for form fields: user[email] -> user_email.
    id = assigns.id || name_to_id(assigns[:name])

    description_id = id && assigns.description && "#{id}-description"
    error_id = id && assigns.errors != [] && "#{id}-errors"

    assign(assigns,
      id: id,
      description_id: description_id,
      error_id: error_id,
      # Errors first: the reason a field is rejected matters more than its hint.
      described_by: describedby([error_id, description_id]),
      invalid?: assigns.errors != []
    )
  end

  defp name_to_id(name) when is_binary(name) do
    name |> String.replace(~r/[\[\]]+/, "_") |> String.trim("_")
  end

  defp name_to_id(_name), do: nil

  defp describedby(ids) do
    case Enum.filter(ids, &is_binary/1) do
      [] -> nil
      ids -> Enum.join(ids, " ")
    end
  end

  # Helper used by inputs to generate form errors
  slot :inner_block, required: true

  defp error(assigns) do
    ~H"""
    <p class="error-message">
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  Renders a breadcrumb navigation with a back button.

  ## Examples

      <.breadcrumb>
        <:crumb navigate={~p"/portfolios"}>Portfolios</:crumb>
        <:crumb navigate={~p"/portfolios/\#{@portfolio.id}"}>{@portfolio.name}</:crumb>
        <:crumb>Current Page</:crumb>
      </.breadcrumb>

  The last crumb is displayed as the page title (h1). The back button navigates
  to the second-to-last crumb's path, or the first crumb if only two exist.
  """
  slot :crumb, required: true do
    attr :navigate, :string
  end

  attr :subtitle, :string, default: nil, doc: "optional subtitle shown next to the title"

  def breadcrumb(assigns) do
    # Back goes to the nearest ancestor crumb with a path. The last crumb is
    # the current page, so it is dropped first — otherwise "back" links to the
    # page you are already on.
    back_path =
      assigns.crumb
      |> Enum.drop(-1)
      |> Enum.reverse()
      |> Enum.find_value(& &1[:navigate])

    assigns = assign(assigns, :back_path, back_path)

    ~H"""
    <div class="breadcrumbs">
      <.link :if={@back_path} navigate={@back_path} class="back" aria-label={gettext("Back")}>
        <span class="icon fa-light-chevron-left" />
      </.link>
      <nav class="crumbs">
        <%= for {crumb, index} <- Enum.with_index(@crumb) do %>
          <%= if index < length(@crumb) - 1 do %>
            <.link :if={crumb[:navigate]} navigate={crumb[:navigate]} class="link">
              {render_slot(crumb)}
            </.link>
            <span :if={!crumb[:navigate]} class="text">{render_slot(crumb)}</span>
            <span class="separator">/</span>
          <% else %>
            <h1 class="title">{render_slot(crumb)}</h1>
            <span :if={@subtitle} class="subtitle">— {@subtitle}</span>
          <% end %>
        <% end %>
      </nav>
    </div>
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition: {"transition-show", "show-start", "show-end"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 332,
      transition: {"transition-hide", "hide-start", "hide-end"}
    )
  end

  @doc """
  Renders a dialog using the native <dialog> element.

  Uses the browser's built-in focus trapping, backdrop, and Escape key handling.

  ## Server-driven usage

  Drive it from an assign with `open`. The hook mirrors that assign, and
  `on_close` fires when the *user* dismisses the dialog so the assign can be
  reset — it does not fire when the server closes it, which would only be
  telling the server something it already knows:

      <.dialog id="settings-dialog" open={@show_settings} on_close={JS.push("close_settings")}>
        <:title>Settings</:title>
        <p>Content here</p>
        <:footer>
          <button class="btn primary" type="submit" form="settings-form">Save</button>
        </:footer>
      </.dialog>

  `open` is what makes it visible — not the presence of the element. Adding
  `:if={@show_settings}` without also passing `open` renders a dialog that
  never opens. Combine the two only when the contents must be rebuilt on every
  open, such as a form that has to reset:

      <.dialog :if={@show_settings} id="settings-dialog" open on_close={JS.push("close_settings")}>

  ## Client-side-only usage

  Keep it always mounted, omit `open`, and toggle with `show_dialog`/`close_dialog`:

      <button phx-click={show_dialog("info-dialog")}>Open</button>

      <.dialog id="info-dialog">
        <p>Some info</p>
      </.dialog>

  Omitting `open` is what marks the dialog client-owned: no `data-open` is
  rendered, and the hook then leaves it alone across re-renders. Passing
  `open={false}` instead would hand control to the server, and the next patch
  touching the dialog would close it out from under the user.

  ## Size variants

      <.dialog id="small" size="sm">...</.dialog>
      <.dialog id="large" size="lg">...</.dialog>
  """

  attr :id, :string, required: true, doc: "unique DOM identifier"
  attr :class, :any, default: nil, doc: "additional dialog classes"

  attr :label, :string,
    default: nil,
    doc: "accessible name used when the dialog has no visible title"

  attr :light_dismiss, :boolean,
    default: false,
    doc: "whether clicking or tapping the backdrop dismisses the dialog"

  attr :open, :boolean,
    default: nil,
    doc: """
    whether the dialog is open. Pass it to let the server drive the dialog;
    omit it entirely for a client-side-only dialog, which leaves the hook to
    ignore patches rather than reading them as a request to close.
    """

  attr :size, :string, default: nil, values: [nil, "sm", "md", "lg", "full"]

  attr :on_close, JS,
    default: %JS{},
    doc: "JS command to run when the user dismisses the dialog. Required whenever `open` is passed."

  slot :title
  slot :actions, doc: "controls rendered beside the close button"
  slot :inner_block, required: true
  slot :footer

  def dialog(assigns) do
    if is_boolean(assigns.open) and assigns.on_close.ops == [] do
      raise ArgumentError, """
      <.dialog id=#{inspect(assigns.id)} open={...}> was given no :on_close.

      A server-driven dialog needs to tell the server when the user dismisses
      it. Without that the assign backing `open` stays true, re-assigning the
      same value produces no diff, and the dialog can never be reopened — while
      the next unrelated patch pops it back open.

          <.dialog id=#{inspect(assigns.id)} open={@show} on_close={JS.push("close")}>

      For a dialog you drive entirely from the client, omit `open` instead.
      """
    end

    ~H"""
    <dialog
      id={@id}
      class={["dialog", @class]}
      phx-hook="Dialog"
      phx-mounted={JS.ignore_attributes("open")}
      closedby={@light_dismiss && "any"}
      aria-labelledby={@title != [] && "#{@id}-title"}
      aria-label={@title == [] && @label}
      data-open={is_boolean(@open) && to_string(@open)}
      data-on-close={@on_close}
    >
      <div class={["dialog-panel", @size]}>
        <div class="dialog-header">
          <h2 :if={@title != []} id={"#{@id}-title"} class="dialog-title">
            {render_slot(@title)}
          </h2>

          <div :if={@actions != []} class="actions">
            {render_slot(@actions)}
          </div>

          <button
            type="button"
            class="dialog-close btn sm no-border icon-only"
            aria-label="Close"
            phx-click={close_dialog(@id)}
          >
            <span class="icon fa-light-xmark" aria-hidden="true" />
          </button>
        </div>

        <div id={"#{@id}-content"} class="dialog-body">
          {render_slot(@inner_block)}
        </div>

        <div :if={@footer != []} class="dialog-footer">
          {render_slot(@footer)}
        </div>
      </div>
    </dialog>
    """
  end

  @doc """
  Returns a JS command that opens a dialog by ID.

      <button phx-click={show_dialog("my-dialog")}>Open</button>
  """
  def show_dialog(js \\ %JS{}, id) when is_binary(id) do
    JS.dispatch(js, "dialog:open", to: "##{id}")
  end

  @doc """
  Returns a JS command that closes a dialog by ID.

      <button phx-click={close_dialog("my-dialog")}>Cancel</button>
  """
  def close_dialog(js \\ %JS{}, id) when is_binary(id) do
    JS.dispatch(js, "dialog:close", to: "##{id}")
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # When using gettext, we typically pass the strings we want
    # to translate as a static argument:
    #
    #     # Translate the number of files with plural rules
    #     dngettext("errors", "1 file", "%{count} files", count)
    #
    # However the error messages in our forms and APIs are generated
    # dynamically, so we need to translate them by calling Gettext
    # with our gettext backend as first argument. Translations are
    # available in the errors.po file (as we use the "errors" domain).
    if count = opts[:count] do
      Gettext.dngettext(YapWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(YapWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end
end
