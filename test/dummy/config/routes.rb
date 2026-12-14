Rails.application.routes.draw do
  mount RailsPulse::Engine => "/rails_pulse"

  root "home#index"

  get "fast", to: "home#fast"
  get "empty_collection", to: "home#empty_collection"
  get "slow", to: "home#slow"
  get  "errors",       to: "home#errors"
  post "errors/raise", to: "home#raise_error", as: :raise_error
  get "search", to: "home#search"
  get "api_simple", to: "home#api_simple"
  get "api_complex", to: "home#api_complex"

  get  "jobs",         to: "jobs#index"
  post "jobs/trigger", to: "jobs#trigger", as: :trigger_job

  get  "exceptions_test",        to: "exceptions_test#index",     as: :exceptions_test
  post "exceptions_test/raise",  to: "exceptions_test#raise_exception", as: :raise_test_exception
  get  "exceptions_test/turbo",  to: "exceptions_test#turbo",     as: :turbo_exceptions_test
  match "exceptions_test/turbo_failure", to: "exceptions_test#turbo_failure", via: %i[get post], as: :turbo_failure

  get  "sign_in", to: "home#index"
  post "sign_in", to: "home#index"

  get  "users", to: "home#index"
  post "users", to: "home#create"

  # Simulate Devise/Warden constraints that touch request env (used by RouteRecognizer tests).
  constraints(->(req) { req.env["warden"].authenticated? }) do
    get "warden_protected", to: "home#index"
  end
  constraints(->(req) { !req.env["warden"].authenticated? }) do
    get "warden_public", to: "home#index"
  end

  get "posts", to: "home#index", as: :posts
  get "posts/:id", to: "home#index", as: :post
  get "partners/:client_id/submissions/:uuid", to: "home#index", as: :partner_submission
end
