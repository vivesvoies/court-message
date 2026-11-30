Rails.application.routes.draw do
  root to: redirect("/teams")

  # Static pages
  get "/.internal/ui", to: "static_pages#ui", as: "ui" unless Rails.env.production?
  get "/terms_and_conditions", to: "static_pages#terms_and_conditions"
  get "/legal_notice", to: "static_pages#legal_notice"

  # Error pages
  get "/403", to: "errors#forbidden"
  get "/404", to: "errors#not_found"
  get "/422", to: "errors#unprocessable"
  get "/500", to: "errors#internal_server"

  authenticate :user, ->(user) { Ability.new(user).can?(:manage, Team) } do
    mount Avo::Engine, at: Avo.configuration.root_path
  end

  # User-facing routes
  devise_for :users, controllers: { registrations: "registrations", invitations: "invitations" }
  devise_scope :user do
    get "/users/await-confirmation", to: "registrations#show", as: :await_confirmation
    get "/users/welcome", to: "invitations#welcome", as: :welcome
  end

  resources :messages, only: [ :new, :create ] do
    # A team's modèle in the composer: its form, then its preview.
    collection do
      get :reminder
      get :reminder_preview
    end
    member do
      post :retry
      post :send_by_sms
    end
    # The message's file, served by our controller only (see MediaController).
    resource :media, only: :show, controller: "media"
  end
  resources :teams, only: [ :index, :show, :edit, :update ] do
    member do
      get :menu, to: "teams#menu"
    end

    resources :conversations, only: [ :index, :show, :new, :create ] do
      member do
        patch :status, to: "read_status#update", as: :read_status
       end
    end
    resources :contacts, only: [ :index, :show, :new, :edit, :create, :update, :destroy ] do
      get :search, on: :collection
      member do
        post :block
        delete :block, action: :unblock, as: :unblock
        patch :channel
      end
    end
    resources :users, only: [ :show, :edit, :update ] do
      resources :templates, only: [ :index, :new, :create, :edit, :update, :create, :destroy ]
    end
  end
  resources :memberships, only: [ :new, :create, :destroy ]

  # Webhooks Vonage calls. These URLs are set in the Vonage dashboard: keep them.
  scope module: "webhooks/vonage", as: :vonage do
    post "inbound_messages", to: "inbound_messages#create", as: :inbound_messages
    post "outbound_messages", to: "statuses#create", as: :statuses
  end

  # Webhooks Meta calls for WhatsApp: GET is its subscription check. This URL
  # is set in the Meta app's dashboard: keep it.
  get "webhooks/whatsapp", to: "webhooks/whatsapp#show", as: :whatsapp_webhook
  post "webhooks/whatsapp", to: "webhooks/whatsapp#create"

  # API polled by our own SMS gateways (SIM modems), token-authenticated.
  namespace :gateway do
    namespace :v1 do
      post "messages/claims", to: "message_claims#create", as: :message_claims
      post "heartbeat", to: "heartbeats#create", as: :heartbeat
      post "loopbacks", to: "loopbacks#create", as: :loopbacks
      resources :messages, only: [ :update ]
      resources :inbound_messages, only: [ :create ]
    end
  end
end
