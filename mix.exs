defmodule PopcornCanvas.MixProject do
  use Mix.Project

  def project do
    [
      app: :popcorn_canvas,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger],
      mod: {PopcornCanvas.Application, []}
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:popcorn, "~> 1.0"},
      {:galixir, "~> 0.35-rc4"}
    ]
  end
end
