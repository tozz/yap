defmodule YapWeb.Router do
  use YapWeb, :router

  import YapWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {YapWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", YapWeb do
    pipe_through :browser

    get "/health-check", HealthCheckController, :index
  end

  # Cacheable, public exports, independent of sessions and build ownership.
  scope "/trees", YapWeb do
    get "/:revision/:file", TreeController, :show
  end

  scope "/gems", YapWeb do
    get "/:revision", TreeController, :gems
    get "/:revision/icons/:file", TreeController, :gem_icon
  end

  scope "/gear", YapWeb do
    get "/:revision/icons/:file", TreeController, :gear_icon
  end

  # Other scopes may use custom stacks.
  # scope "/api", YapWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:yap, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: YapWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Authentication routes

  scope "/", YapWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{YapWeb.UserAuth, :require_authenticated}] do
      live "/users/settings", UserLive.Settings, :edit
      live "/stash", StashLive, :index
      live "/builds/plan", CharacterLive, :new
      live "/builds/:id/explore", ExploreLive, :show
    end

    get "/users/settings/confirm-email/:token", UserSessionController, :confirm_email

    scope "/" do
      pipe_through :require_sudo_mode

      post "/users/update-password", UserSessionController, :update_password
      delete "/users/log-out-all", UserSessionController, :delete_all
    end
  end

  scope "/", YapWeb do
    pipe_through [:browser]

    live_session :current_user,
      on_mount: [{YapWeb.UserAuth, :mount_current_scope}] do
      live "/", PlannerLive, :choose
      live "/builds", PlannerLive, :library
      live "/builds/:id", PlannerLive, :edit
      live "/s/:token", PlannerLive, :shared

      if Application.compile_env(:yap, :dev_routes) do
        live "/dev/ui", DevLive.UI, :index
      end

      live "/users/register", UserLive.Registration, :new
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end
end
