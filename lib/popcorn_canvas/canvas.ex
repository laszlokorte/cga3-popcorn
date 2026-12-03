defmodule PopcornCanvas.Canvas do
  use GenServer

  alias Galixir.Algebras.CGA3
  alias Popcorn.JS

  @name __MODULE__
  @palette [
    "#b45309",
    "#2563eb",
    "#15803d",
    "#be185d",
    "#7c3aed",
    "#0f766e",
    "#c2410c",
    "#4f46e5",
    "#a21caf",
    "#047857",
    "#b91c1c",
    "#0369a1",
    "#ca8a04",
    "#6d28d9",
    "#0e7490",
    "#9f1239"
  ]

  def start_link(_opts), do: GenServer.start_link(__MODULE__, [], name: @name)

  @impl true
  def init(_opts) do
    {:ok,
     %{
       camera: %{yaw: 0.0, pitch: 0.3, radius: 10.0},
       focus: {0.0, 0.0, 0.0},
       elements: [],
       show_sum: false,
       show_meet: true,
       show_gp: false
     }, {:continue, :mount}}
  end

  @impl true
  def handle_continue(:mount, state) do
    with :ok <- JS.await_ready() do
      JS.run!(
        """
        ({ pid }, { cast }) => {
          const scene = document.querySelector("#cga3-scene");
          document.querySelector("#cga3-controls").addEventListener("click", (event) => {
            const button = event.target.closest("button[data-action]");
            if (!button || !event.currentTarget.contains(button)) return;
            event.preventDefault();
            event.stopPropagation();
            cast(pid, { action: button.dataset.action, kind: button.dataset.kind || "", axis: button.dataset.axis || "", index: button.dataset.index ?? null, result: button.dataset.result || "" });
          });
          document.querySelector("#cga3-zoom").addEventListener("input", (event) => cast(pid, { action: "zoom", value: Number(event.target.value) }));
          let last = null;
          scene.addEventListener("pointerdown", (event) => {
            if (event.isPrimary && (event.pointerType !== "mouse" || event.button === 0)) {
              scene.setPointerCapture(event.pointerId);
              last = [event.clientX, event.clientY];
            }
          });
          scene.addEventListener("pointermove", (event) => {
            if (!last || !scene.hasPointerCapture(event.pointerId)) return;
            const dx = event.clientX - last[0], dy = event.clientY - last[1];
            last = [event.clientX, event.clientY];
            cast(pid, { action: "rotate", h: -dx / window.innerWidth * 20, v: dy / window.innerHeight * 20 });
          });
          scene.addEventListener("pointerup", () => { last = null; });
          scene.addEventListener("pointercancel", () => { last = null; });
          scene.addEventListener("wheel", (event) => {
            event.preventDefault();
            cast(pid, { action: "zoom_by", value: event.deltaY / window.innerHeight * 2 });
          }, { passive: false });
        }
        """,
        %{pid: self()}
      )

      draw(state)
    end

    {:noreply, state}
  end

  @impl true
  def handle_cast(%{"action" => "add", "kind" => kind, "axis" => axis}, state),
    do: add_element(state, kind, axis)

  def handle_cast(%{"action" => "add", "kind" => kind}, state), do: add_element(state, kind, "z")

  def handle_cast(%{"action" => "rotate", "h" => h, "v" => v}, state) do
    camera = state.camera
    pitch = clamp(camera.pitch + v * 0.5, -:math.pi() / 2.05, :math.pi() / 2.05)
    update(%{state | camera: %{camera | yaw: camera.yaw + h * 0.5, pitch: pitch}})
  end

  def handle_cast(%{"action" => "zoom", "value" => value}, state) when is_number(value),
    do: update(put_in(state.camera.radius, clamp(value, 1, 100)))

  def handle_cast(%{"action" => "zoom_by", "value" => value}, state) when is_number(value),
    do: update(put_in(state.camera.radius, clamp(state.camera.radius * :math.exp(value), 1, 100)))

  def handle_cast(%{"action" => "reset"}, state),
    do: update(%{state | camera: %{yaw: 0.0, pitch: 0.3, radius: 10.0}, focus: {0.0, 0.0, 0.0}})

  def handle_cast(%{"action" => "clear"}, state), do: update(%{state | elements: []})

  def handle_cast(%{"action" => "dual", "index" => index}, state),
    do: transform_element(state, index, &CGA3.dual/1)

  def handle_cast(%{"action" => "negate", "index" => index}, state),
    do: transform_element(state, index, &CGA3.scale(-1, &1))

  def handle_cast(%{"action" => "delete", "index" => index}, state) do
    case parse_index(index, length(state.elements)) do
      {:ok, index} -> update(%{state | elements: List.delete_at(state.elements, index)})
      :error -> {:noreply, state}
    end
  end

  def handle_cast(%{"action" => "toggle", "result" => result}, state) do
    key =
      case result do
        "sum" -> :show_sum
        "meet" -> :show_meet
        "gp" -> :show_gp
        _ -> nil
      end

    if key, do: update(Map.update!(state, key, &(!&1))), else: {:noreply, state}
  end

  def handle_cast(_, state), do: {:noreply, state}

  defp add_element(state, _kind, _axis) when length(state.elements) >= 16, do: {:noreply, state}

  defp add_element(state, kind, axis) do
    {x, y, z} = axis_offset(axis)
    {object, params} = primitive(kind, {x, y, z})

    if is_nil(object) do
      {:noreply, state}
    else
      color = Enum.at(@palette, length(state.elements), "#111827")

      update(%{
        state
        | elements:
            state.elements ++ [%{object: object, kind: kind, params: params, color: color}]
      })
    end
  end

  defp primitive("point", {x, y, z}), do: {CGA3.point(x, y, z), %{x: x, y: y, z: z, radius: 0.1}}

  defp primitive("sphere", {x, y, z}) do
    sphere = CGA3.sphere(CGA3.point(x, y, z), 1.0)

    {sphere, %{x: x, y: y, z: z, radius: 1.0}}
  end

  defp primitive("plane", {x, y, z}) do
    axis = axis_key({x, y, z})
    plane = plane_element(axis)
    {plane, %{x: 0.0, y: 0.0, z: 0.0, radius: 4.0, axis: axis}}
  end

  defp primitive("line", {x, y, z}) do
    axis = axis_key({x, y, z})
    {line_element(axis), %{x: 0.0, y: 0.0, z: 0.0, radius: 4.0, axis: axis}}
  end

  defp primitive("circle", {x, y, z}) do
    axis = axis_key({x, y, z})
    circle = CGA3.meet(plane_element(axis), CGA3.sphere(CGA3.point(x, y, z), 1.0))
    {circle, %{x: x, y: y, z: z, radius: 1.0, axis: axis}}
  end

  defp primitive("point_pair", {x, y, z}),
    do: {point_pair({x, y, z}), %{x: x, y: y, z: z, radius: 1.0, axis: axis_key({x, y, z})}}

  defp primitive(_, _), do: {nil, %{}}

  defp line_element("x"), do: CGA3.line(CGA3.point(-5, 0, 0), CGA3.point(5, 0, 0))
  defp line_element("y"), do: CGA3.line(CGA3.point(0, -5, 0), CGA3.point(0, 5, 0))
  defp line_element(_), do: CGA3.line(CGA3.point(0, 0, -5), CGA3.point(0, 0, 5))

  defp point_pair({x, y, z}) do
    {first, second} =
      case axis_key({x, y, z}) do
        "x" -> {{x - 1, y, z}, {x + 1, y, z}}
        "y" -> {{x, y - 1, z}, {x, y + 1, z}}
        _ -> {{x, y, z - 1}, {x, y, z + 1}}
      end

    CGA3.wedge(
      CGA3.point(elem(first, 0), elem(first, 1), elem(first, 2)),
      CGA3.point(elem(second, 0), elem(second, 1), elem(second, 2))
    )
  end

  defp plane_element("x"), do: CGA3.plane({1.0, 0.0, 0.0}, 0.0)
  defp plane_element("y"), do: CGA3.plane({0.0, 1.0, 0.0}, 0.0)
  defp plane_element(_), do: CGA3.plane({0.0, 0.0, 1.0}, 0.0)

  defp axis_offset("origin"), do: {0.0, 0.0, 0.0}
  defp axis_offset("x"), do: {1.0, 0.0, 0.0}
  defp axis_offset("y"), do: {0.0, 1.0, 0.0}
  defp axis_offset(_), do: {0.0, 0.0, 1.0}
  defp axis_key({x, _, _}) when x == 1.0, do: "x"
  defp axis_key({_, y, _}) when y == 1.0, do: "y"
  defp axis_key(_), do: "z"

  defp transform_element(state, index, fun) do
    case parse_index(index, length(state.elements)) do
      {:ok, index} ->
        element = Enum.at(state.elements, index)
        element = Map.update!(element, :object, fun)
        update(%{state | elements: List.replace_at(state.elements, index, element)})

      :error ->
        {:noreply, state}
    end
  end

  defp parse_index(index, length) when is_integer(index),
    do: parse_index(Integer.to_string(index), length)

  defp parse_index(index, length) when is_binary(index) do
    case Integer.parse(index) do
      {n, ""} when n >= 0 and n < length -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_index(_, _), do: :error

  defp update(state) do
    draw(state)
    {:noreply, state}
  end

  defp draw(state) do
    svg = render_scene(state)
    elements = render_element_list(state.elements)

    JS.run!(
      "({ svg, elements, radius, count, sum, meet, gp, sumExpression, meetExpression, gpExpression }) => { document.querySelector('#cga3-scene-content').innerHTML = svg; document.querySelector('#cga3-elements').innerHTML = elements; document.querySelector('#cga3-zoom').value = radius; document.querySelector('#cga3-count').textContent = count; document.querySelector('#toggle-sum').textContent = sum ? 'Hide' : 'Show'; document.querySelector('#toggle-meet').textContent = meet ? 'Hide' : 'Show'; document.querySelector('#toggle-gp').textContent = gp ? 'Hide' : 'Show'; document.querySelector('#sum-expression').textContent = sumExpression; document.querySelector('#meet-expression').textContent = meetExpression; document.querySelector('#gp-expression').textContent = gpExpression; }",
      %{
        svg: svg,
        elements: elements,
        radius: state.camera.radius,
        count: length(state.elements),
        sum: state.show_sum,
        meet: state.show_meet,
        gp: state.show_gp,
        sumExpression: result_expression(sum_all(state.elements)),
        meetExpression: result_expression(meet_all(state.elements)),
        gpExpression: result_expression(gp_all(state.elements))
      }
    )
  end

  defp result_expression(nil), do: "—"
  defp result_expression(object), do: inspect(object, limit: :infinity)

  defp render_element_list(elements) do
    elements
    |> Enum.with_index()
    |> Enum.map_join(fn {element, index} ->
      expression = element.object |> inspect(limit: :infinity) |> escape_html()

      "<div class=\"element\" style=\"--color:#{element.color}\"><div class=\"element-info\"><span class=\"element-name\">#{element.kind} #{index + 1}</span><code class=\"element-expression\" title=\"#{expression}\">#{expression}</code></div><button type=\"button\" data-action=\"dual\" data-index=\"#{index}\">Dual</button><button type=\"button\" data-action=\"negate\" data-index=\"#{index}\">Negate</button><button type=\"button\" data-action=\"delete\" data-index=\"#{index}\" aria-label=\"Delete #{element.kind} #{index + 1}\">×</button></div>"
    end)
  end

  defp escape_html(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  defp render_scene(state) do
    camera = camera_frame(state.camera, state.focus)

    grid =
      for n <- -5..5, into: [] do
        [project_line(camera, {-5, n, 0}, {5, n, 0}), project_line(camera, {n, -5, 0}, {n, 5, 0})]
      end
      |> List.flatten()
      |> Enum.reject(&is_nil/1)

    shapes =
      state.elements
      |> Enum.with_index()
      |> Enum.flat_map(fn {element, _index} ->
        render_operation(element.object, element.color, camera)
      end)

    results = render_results(state, camera)
    Enum.join(grid ++ shapes ++ results, "")
  end

  defp render_element(%{kind: "point", params: p, color: color}, _i, camera) do
    case project(camera, {p.x, p.y, p.z}) do
      nil -> []
      {x, y, depth} -> [circle(x, y, max(1.0, 3 / :math.sqrt(depth)), color, "#fff", "2")]
    end
  end

  defp render_element(%{kind: "sphere", params: p, color: color}, _i, camera) do
    fill = sphere_camera_fill(p, camera, color)

    latitudes =
      Enum.map(
        [-:math.pi() / 3, -:math.pi() / 6, 0.0, :math.pi() / 6, :math.pi() / 3],
        fn latitude ->
          sphere_path(
            sphere_latitude_points(p, p.radius, latitude),
            p,
            camera,
            color,
            "1",
            "0.55"
          )
        end
      )

    longitudes =
      for index <- 0..3 do
        longitude = index * :math.pi() / 4

        sphere_path(
          sphere_longitude_points(p, p.radius, longitude),
          p,
          camera,
          color,
          "1",
          "0.65"
        )
      end

    fill ++ latitudes ++ longitudes
  end

  defp render_element(_, _, _), do: []

  defp render_results(state, camera) do
    results = [
      {state.show_sum, "#7c3aed", fn -> sum_all(state.elements) end},
      {state.show_meet, "#dc2626", fn -> meet_all(state.elements) end},
      {state.show_gp, "#0891b2", fn -> gp_all(state.elements) end}
    ]

    Enum.flat_map(results, fn
      {true, color, operation} when length(state.elements) >= 2 ->
        case operation.() do
          nil -> []
          object -> render_operation(object, color, camera)
        end

      _ ->
        []
    end)
  end

  defp render_operation(object, color, camera) do
    object
    |> CGA3.grades()
    |> Enum.flat_map(fn grade ->
      component = CGA3.grade(object, grade)
      render_operation_component(component, color, camera)
    end)
  rescue
    _ -> []
  end

  defp render_operation_component(component, color, camera) do
    case render_result_component(component, color, camera) do
      [] -> render_result_component(CGA3.dual(component), color, camera)
      rendered -> rendered
    end
  rescue
    _ -> []
  end

  defp render_result_component(object, color, camera) do
    cond do
      CGA3.point?(object) ->
        object |> CGA3.point_coordinates() |> then(&render_result_point(camera, &1, color))

      CGA3.sphere?(object) ->
        case CGA3.sphere_parameters(object) do
          {:sphere, {:real, {x, y, z}, radius}} ->
            render_element(
              %{kind: "sphere", params: %{x: x, y: y, z: z, radius: radius}, color: color},
              0,
              camera
            )

          _ ->
            []
        end

      CGA3.plane?(object) ->
        {normal, distance} = CGA3.plane_parameters(object)
        render_result_plane(camera, normal, distance, color)

      CGA3.line?(object) ->
        {point, direction} = CGA3.line_parameters(object)
        render_result_line(camera, point, direction, color)

      CGA3.point_pair?(object) ->
        render_result_point_pair(camera, CGA3.point_pair_parameters(object), color)

      CGA3.circle?(object) ->
        render_result_circle(camera, CGA3.circle_parameters(object), color)

      true ->
        case scene_point_coordinates(object) do
          nil -> []
          coords -> render_result_point(camera, coords, color)
        end
    end
  end

  defp render_result_line(camera, {x, y, z}, {dx, dy, dz}, color) do
    first = {x - 10_000 * dx, y - 10_000 * dy, z - 10_000 * dz}
    second = {x + 10_000 * dx, y + 10_000 * dy, z + 10_000 * dz}

    case project_segment(camera, first, second) do
      {{x1, y1, _}, {x2, y2, _}} -> [line(x1, y1, x2, y2, color, "1.8", "0.9")]
      nil -> []
    end
  end

  defp render_result_plane(camera, {nx, ny, nz}, distance, color) do
    normal = normalize({nx, ny, nz})
    origin = {nx * distance, ny * distance, nz * distance}
    reference = if abs(elem(normal, 2)) < 0.9, do: {0.0, 0.0, 1.0}, else: {0.0, 1.0, 0.0}
    u = normalize(cross(normal, reference))
    v = normalize(cross(normal, u))
    extent = 4.0

    corners = [
      point_on_plane(origin, u, v, -extent, -extent),
      point_on_plane(origin, u, v, extent, -extent),
      point_on_plane(origin, u, v, extent, extent),
      point_on_plane(origin, u, v, -extent, extent)
    ]

    fill = projected_polygon(corners, camera, color, "0.12")

    grid =
      for offset <- -4..4 do
        a = offset * extent / 4

        [
          project_line_color(
            camera,
            point_on_plane(origin, u, v, a, -extent),
            point_on_plane(origin, u, v, a, extent),
            color
          ),
          project_line_color(
            camera,
            point_on_plane(origin, u, v, -extent, a),
            point_on_plane(origin, u, v, extent, a),
            color
          )
        ]
      end
      |> List.flatten()

    fill ++ grid
  end

  defp render_result_circle(camera, {:circle, {:real, {x, y, z}, radius, normal}}, color) do
    {nx, ny, nz} = normalize(normal)
    reference = if abs(nz) < 0.9, do: {0.0, 0.0, 1.0}, else: {0.0, 1.0, 0.0}
    u = normalize(cross({nx, ny, nz}, reference))
    v = normalize(cross({nx, ny, nz}, u))

    points =
      for step <- 0..96 do
        angle = step * 2 * :math.pi() / 96

        {x + radius * (:math.cos(angle) * elem(u, 0) + :math.sin(angle) * elem(v, 0)),
         y + radius * (:math.cos(angle) * elem(u, 1) + :math.sin(angle) * elem(v, 1)),
         z + radius * (:math.cos(angle) * elem(u, 2) + :math.sin(angle) * elem(v, 2))}
      end

    projected_polygon(points, camera, color, "0.12") ++
      projected_path(points, camera, color, "none", "1.8", "0.9")
  end

  defp render_result_circle(camera, {:circle, {:tangent, {x, y, z}, _radius, _normal}}, color),
    do: render_result_point(camera, {x, y, z}, color)

  defp render_result_circle(_camera, _parameters, _color), do: []

  defp render_result_point_pair(camera, {:real, {ax, ay, az}, {bx, by, bz}}, color) do
    render_result_point(camera, {ax, ay, az}, color) ++
      render_result_point(camera, {bx, by, bz}, color)
  end

  defp render_result_point_pair(camera, {:tangent, {x, y, z}}, color),
    do: render_result_point(camera, {x, y, z}, color)

  defp render_result_point_pair(_camera, _parameters, _color), do: []

  defp scene_point_coordinates(object) do
    if CGA3.point?(object) do
      CGA3.point_coordinates(object)
    else
      meet_point_coordinates(object)
    end
  end

  defp meet_point_coordinates(object) do
    if CGA3.grades(object) == [2] do
      epm = CGA3.coefficient(object, :epm)
      e1p = CGA3.coefficient(object, :e1p)
      e1m = CGA3.coefficient(object, :e1m)
      e2p = CGA3.coefficient(object, :e2p)
      e2m = CGA3.coefficient(object, :e2m)
      e3p = CGA3.coefficient(object, :e3p)
      e3m = CGA3.coefficient(object, :e3m)
      e12 = CGA3.coefficient(object, :e12)
      e13 = CGA3.coefficient(object, :e13)
      e23 = CGA3.coefficient(object, :e23)

      scale =
        [epm, e1p, e1m, e2p, e2m, e3p, e3m, e12, e13, e23]
        |> Enum.map(&abs/1)
        |> Enum.max(fn -> 0.0 end)

      tolerance = scale * 1.0e-8

      if epm != 0 and scale > 0 and
           Enum.all?([e1p - e1m, e2p - e2m, e3p - e3m, e12, e13, e23], &(abs(&1) <= tolerance)) do
        {-e1p / epm, -e2p / epm, -e3p / epm}
      end
    end
  end

  defp render_result_point(camera, {x, y, z}, color) do
    case project(camera, {x, y, z}) do
      nil ->
        []

      {screen_x, screen_y, depth} ->
        [circle(screen_x, screen_y, max(1.0, 3 / :math.sqrt(depth)), color, "none", "0")]
    end
  end

  defp sum_all([]), do: CGA3.zero()

  defp sum_all([first | rest]) do
    first = normalize_for_sum(first.object)
    Enum.reduce(rest, first, fn item, acc -> CGA3.add(acc, normalize_for_sum(item.object)) end)
  end

  defp normalize_for_sum(object) do
    case CGA3.normalize(object) do
      {:ok, normalized} -> normalized
      :error -> object
    end
  end

  defp meet_all([]), do: CGA3.one()

  defp meet_all([first | rest]),
    do: Enum.reduce(rest, first.object, fn item, acc -> CGA3.meet(acc, item.object) end)

  defp gp_all([]), do: CGA3.one()

  defp gp_all([first | rest]),
    do: Enum.reduce(rest, first.object, fn item, acc -> CGA3.gp(acc, item.object) end)

  defp camera_frame(%{yaw: yaw, pitch: pitch, radius: radius}, {fx, fy, fz}) do
    eye =
      {fx + radius * :math.cos(pitch) * :math.cos(yaw),
       fy + radius * :math.cos(pitch) * :math.sin(yaw), fz + radius * :math.sin(pitch)}

    forward = normalize({fx - elem(eye, 0), fy - elem(eye, 1), fz - elem(eye, 2)})
    right = normalize(cross(forward, {0.0, 0.0, 1.0}))
    up = cross(right, forward)
    {eye, right, up, forward}
  end

  defp project({eye, right, up, forward}, {x, y, z}) do
    dx = x - elem(eye, 0)
    dy = y - elem(eye, 1)
    dz = z - elem(eye, 2)
    depth = dx * elem(forward, 0) + dy * elem(forward, 1) + dz * elem(forward, 2)

    if depth <= 0.05 do
      nil
    else
      sx = 100 * (dx * elem(right, 0) + dy * elem(right, 1) + dz * elem(right, 2)) / depth
      sy = -100 * (dx * elem(up, 0) + dy * elem(up, 1) + dz * elem(up, 2)) / depth
      if abs(sx) > 500 or abs(sy) > 500, do: nil, else: {sx, sy, depth}
    end
  end

  defp sphere_path(points, _center, camera, color, width, opacity) do
    projected_path(points, camera, color, "none", width, opacity)
  end

  defp projected_polygon(points, camera, color, opacity) do
    case Enum.map(points, &project(camera, &1)) do
      projected when length(projected) >= 3 ->
        if Enum.any?(projected, &is_nil/1) do
          []
        else
          coordinates =
            Enum.map_join(projected, " ", fn {x, y, _depth} -> "#{fmt(x)},#{fmt(y)}" end)

          [
            "<polygon points=\"#{coordinates}\" fill=\"#{color}\" fill-opacity=\"#{opacity}\" stroke=\"none\" pointer-events=\"none\"/>"
          ]
        end

      _ ->
        []
    end
  end

  defp sphere_camera_fill(p, {eye, right, up, forward}, color) do
    relative = {p.x - elem(eye, 0), p.y - elem(eye, 1), p.z - elem(eye, 2)}
    camera_x = dot(relative, right)
    camera_y = dot(relative, up)
    camera_z = dot(relative, forward)
    radius_squared = p.radius * p.radius
    distance_squared = camera_x * camera_x + camera_y * camera_y + camera_z * camera_z

    if distance_squared > radius_squared and camera_z * camera_z > radius_squared do
      determinant_term = distance_squared - radius_squared
      a = camera_x * camera_x - determinant_term
      b = camera_x * camera_y
      c = camera_y * camera_y - determinant_term
      determinant = a * c - b * b

      if abs(determinant) > 1.0e-12 do
        center_u = (-c * camera_x * camera_z + b * camera_y * camera_z) / determinant
        center_v = (b * camera_x * camera_z - a * camera_y * camera_z) / determinant

        constant = camera_z * camera_z - determinant_term

        at_center =
          a * center_u * center_u + 2 * b * center_u * center_v + c * center_v * center_v +
            2 * camera_x * camera_z * center_u + 2 * camera_y * camera_z * center_v + constant

        root = :math.sqrt((a - c) * (a - c) + 4 * b * b)
        lambda_a = (a + c + root) / 2
        lambda_b = (a + c - root) / 2

        if lambda_a < 0 and lambda_b < 0 and at_center > 0 do
          radius_a = 100 * :math.sqrt(-at_center / lambda_a)
          radius_b = 100 * :math.sqrt(-at_center / lambda_b)
          angle = -0.5 * :math.atan2(2 * b, a - c) * 180 / :math.pi()
          x = 100 * center_u
          y = -100 * center_v

          [
            "<ellipse cx=\"#{fmt(x)}\" cy=\"#{fmt(y)}\" rx=\"#{fmt(radius_a)}\" ry=\"#{fmt(radius_b)}\" transform=\"rotate(#{fmt(angle)} #{fmt(x)} #{fmt(y)})\" fill=\"#{color}\" fill-opacity=\"0.12\" stroke=\"none\" pointer-events=\"none\"/>"
          ]
        else
          []
        end
      else
        []
      end
    else
      []
    end
  end

  defp dot({ax, ay, az}, {bx, by, bz}), do: ax * bx + ay * by + az * bz

  defp projected_path(points, camera, stroke, fill, width, opacity) do
    projected = Enum.map(points, &if(is_nil(&1), do: nil, else: project(camera, &1)))

    path =
      projected
      |> Enum.chunk_by(&is_nil/1)
      |> Enum.filter(fn
        [{_, _, _} | _] = segment -> length(segment) >= 2
        _ -> false
      end)
      |> Enum.map_join(" ", fn [{x, y, _} | rest] ->
        "M #{fmt(x)} #{fmt(y)} " <>
          Enum.map_join(rest, " ", fn {a, b, _} -> "L #{fmt(a)} #{fmt(b)}" end)
      end)

    if path == "",
      do: [],
      else: [
        "<path d=\"#{path}\" fill=\"#{fill}\" stroke=\"#{stroke}\" stroke-width=\"#{width}\" opacity=\"#{opacity}\" vector-effect=\"non-scaling-stroke\"/>"
      ]
  end

  defp project_line(camera, first, second) do
    case project_segment(camera, first, second) do
      {{x1, y1, _}, {x2, y2, _}} -> line(x1, y1, x2, y2, "#94a3b8", "0.55", "0.25")
      nil -> nil
    end
  end

  defp project_line_color(camera, first, second, color) do
    case project_segment(camera, first, second) do
      {{x1, y1, _}, {x2, y2, _}} -> line(x1, y1, x2, y2, color, "0.8", "0.45")
      nil -> ""
    end
  end

  defp project_segment({eye, right, up, forward} = camera, first, second) do
    camera_point = fn {x, y, z} ->
      delta = {x - elem(eye, 0), y - elem(eye, 1), z - elem(eye, 2)}
      {dot(delta, right), dot(delta, up), dot(delta, forward)}
    end

    {x1, y1, z1} = camera_point.(first)
    {x2, y2, z2} = camera_point.(second)

    inequalities = [
      {z1 - 0.05, z2 - 0.05},
      {z1 - x1, z2 - x2},
      {z1 + x1, z2 + x2},
      {z1 - y1, z2 - y2},
      {z1 + y1, z2 + y2}
    ]

    case clip_segment(inequalities, 0.0, 1.0) do
      nil ->
        nil

      {start_t, end_t} ->
        {first_x, first_y, first_z} = first
        {second_x, second_y, second_z} = second

        interpolate = fn t ->
          {first_x + (second_x - first_x) * t, first_y + (second_y - first_y) * t,
           first_z + (second_z - first_z) * t}
        end

        case {project(camera, interpolate.(start_t)), project(camera, interpolate.(end_t))} do
          {{x1, y1, depth1}, {x2, y2, depth2}} -> {{x1, y1, depth1}, {x2, y2, depth2}}
          _ -> nil
        end
    end
  end

  defp clip_segment([], start_t, end_t), do: {start_t, end_t}

  defp clip_segment([{at_start, at_end} | rest], start_t, end_t) do
    delta = at_end - at_start

    cond do
      at_start < 0 and at_end < 0 ->
        nil

      at_start >= 0 and at_end >= 0 ->
        clip_segment(rest, start_t, end_t)

      delta == 0 ->
        nil

      at_start < 0 ->
        crossing = -at_start / delta
        clip_segment(rest, max(start_t, crossing), end_t)

      true ->
        crossing = -at_start / delta
        clip_segment(rest, start_t, min(end_t, crossing))
    end
  end

  defp sphere_latitude_points(p, radius, latitude) do
    ring_radius = radius * :math.cos(latitude)
    height = radius * :math.sin(latitude)

    for step <- 0..96 do
      longitude = step * 2 * :math.pi() / 96

      {p.x + ring_radius * :math.cos(longitude), p.y + ring_radius * :math.sin(longitude),
       p.z + height}
    end
  end

  defp sphere_longitude_points(p, radius, longitude) do
    for step <- 0..96 do
      angle = step * 2 * :math.pi() / 96
      horizontal = radius * :math.cos(angle)
      vertical = radius * :math.sin(angle)

      {p.x + horizontal * :math.cos(longitude), p.y + horizontal * :math.sin(longitude),
       p.z + vertical}
    end
  end

  defp line(x1, y1, x2, y2, color, width, opacity),
    do:
      "<line x1=\"#{fmt(x1)}\" y1=\"#{fmt(y1)}\" x2=\"#{fmt(x2)}\" y2=\"#{fmt(y2)}\" stroke=\"#{color}\" stroke-width=\"#{width}\" opacity=\"#{opacity}\" vector-effect=\"non-scaling-stroke\"/>"

  defp circle(x, y, r, color, stroke, width),
    do:
      "<circle cx=\"#{fmt(x)}\" cy=\"#{fmt(y)}\" r=\"#{fmt(r)}\" fill=\"#{color}\" stroke=\"#{stroke}\" stroke-width=\"#{width}\" vector-effect=\"non-scaling-stroke\"/>"

  defp fmt(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 2)
  defp fmt(value), do: to_string(value)

  defp point_on_plane({x, y, z}, {ux, uy, uz}, {vx, vy, vz}, a, b),
    do: {x + a * ux + b * vx, y + a * uy + b * vy, z + a * uz + b * vz}

  defp normalize({x, y, z}) do
    length = :math.sqrt(x * x + y * y + z * z)
    if length < 1.0e-9, do: {0.0, 1.0, 0.0}, else: {x / length, y / length, z / length}
  end

  defp cross({ax, ay, az}, {bx, by, bz}),
    do: {ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx}

  defp clamp(value, minimum, maximum), do: max(minimum, min(maximum, value))
end
