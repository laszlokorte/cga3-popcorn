defmodule PopcornCanvas.Canvas do
  use GenServer

  alias Galixir.Algebras.CGA3
  alias Popcorn.JS

  @name __MODULE__
  @vector_field_segments 40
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
    {plane, plane_params} = primitive("plane", {0.0, 0.0, 0.0})
    {sphere, sphere_params} = primitive("sphere", {0.0, 0.0, 0.0})

    elements = [
      %{
        object: normalize_object(plane),
        kind: "plane",
        params: plane_params,
        color: Enum.at(@palette, 0)
      },
      %{
        object: normalize_object(sphere),
        kind: "sphere",
        params: sphere_params,
        color: Enum.at(@palette, 1)
      }
    ]

    {:ok,
     %{
       camera: %{yaw: :math.pi() / 4, pitch: 0.3, radius: 10.0},
       focus: {0.0, 0.0, 0.0},
       elements: elements,
       selected_index: nil,
       show_sum: false,
       show_meet: true,
       show_gp: false,
       show_point_cloud: true,
       show_vector_field: true,
       show_grid: true,
       point_cloud_color: "#f97316",
       vector_field_color: "#38bdf8",
       point_cloud_transform: "gp",
       point_cloud_offset: {0.0, 0.0, 0.0},
       point_cloud_points: letter_point_cloud(),
       vector_field_points: vector_field_cloud(),
       algebra_cache_key: nil,
       sum_result: nil,
       meet_result: nil,
       gp_result: nil,
       overlay_operation_key: nil,
       overlay_transform: nil,
       transformed_point_cloud_key: nil,
       transformed_point_cloud: [],
       vector_field_cache_key: nil,
       vector_field_cache: [],
       draw_key: nil
     }, {:continue, :mount}}
  end

  @impl true
  def handle_continue(:mount, state) do
    state = prepare_overlay_cache(state)

    state =
      with :ok <- JS.await_ready() do
        JS.run!(
          """
          ({ pid }, { cast }) => {
            const scene = document.querySelector("#cga3-scene");
            document.querySelector("#export-svg").addEventListener("click", () => {
              const svg = scene.cloneNode(true);
              const { width, height } = scene.getBoundingClientRect();
              svg.setAttribute("xmlns", "http://www.w3.org/2000/svg");
              svg.setAttribute("width", Math.round(width));
              svg.setAttribute("height", Math.round(height));
              const presentationProperties = ["fill", "fill-opacity", "stroke", "stroke-width", "stroke-opacity", "stroke-linecap", "stroke-linejoin", "stroke-dasharray", "stroke-dashoffset", "opacity", "vector-effect"];
              const originals = [scene, ...scene.querySelectorAll("*")];
              const clones = [svg, ...svg.querySelectorAll("*")];
              originals.forEach((element, index) => {
                const computed = getComputedStyle(element);
                for (const property of presentationProperties) {
                  clones[index].setAttribute(property, computed.getPropertyValue(property));
                }
              });
              const source = new XMLSerializer().serializeToString(svg);
              const url = URL.createObjectURL(new Blob([source], { type: "image/svg+xml;charset=utf-8" }));
              const link = document.createElement("a");
              link.href = url;
              const timestamp = new Date().toISOString().replace(/[:.]/g, "-");
              link.download = `cga3-scene-${timestamp}.svg`;
              link.click();
              URL.revokeObjectURL(url);
            });
            document.querySelector("#selected-element-panel").addEventListener("click", (event) => {
              const button = event.target.closest('button[data-action="deselect"]');
              if (button) cast(pid, { action: "deselect" });
            });
            document.querySelector("#cga3-controls").addEventListener("click", (event) => {
              const button = event.target.closest("button[data-action]");
              if (!button || !event.currentTarget.contains(button)) return;
              event.preventDefault();
              event.stopPropagation();
              const result = button.dataset.result || (button.dataset.action === "apply" ? document.querySelector('input[name="point-cloud-transform"]:checked')?.value || "gp" : "");
              if (button.dataset.action === "select") {
                document.querySelectorAll(".element-select").forEach((item) => item.setAttribute("aria-pressed", item === button ? "true" : "false"));
              }
              cast(pid, { action: button.dataset.action, kind: button.dataset.kind || "", axis: button.dataset.axis || "", index: button.dataset.index ?? null, result });
            });
            let pendingFrame = {};
            let frameQueued = false;
            const scheduleFrameUpdate = (key, value, accumulate = false) => {
              pendingFrame[key] = accumulate ? (pendingFrame[key] || 0) + value : value;
              if (frameQueued) return;
              frameQueued = true;
              requestAnimationFrame(() => {
                const update = pendingFrame;
                pendingFrame = {};
                frameQueued = false;
                cast(pid, { action: "frame", ...update });
              });
            };

            document.querySelector("#cga3-zoom").addEventListener("input", (event) => scheduleFrameUpdate("radius", Number(event.target.value)));
            document.querySelector("#toggle-point-cloud").addEventListener("change", (event) => cast(pid, { action: "point_cloud", value: event.target.checked }));
            document.querySelector("#toggle-vector-field").addEventListener("change", (event) => cast(pid, { action: "vector_field", value: event.target.checked }));
            document.querySelector("#toggle-grid").addEventListener("change", (event) => cast(pid, { action: "grid", value: event.target.checked }));
            document.querySelector("#point-cloud-color").addEventListener("input", (event) => scheduleFrameUpdate("point_cloud_color", event.target.value));
            document.querySelector("#vector-field-color").addEventListener("input", (event) => scheduleFrameUpdate("vector_field_color", event.target.value));
            document.querySelectorAll('input[name="point-cloud-transform"]').forEach((radio) => radio.addEventListener("change", (event) => {
              if (event.target.checked) cast(pid, { action: "point_cloud_transform", value: event.target.value });
            }));
            for (const axis of ["x", "y", "z"]) {
              document.querySelector(`#point-cloud-offset-${axis}`).addEventListener("input", (event) => scheduleFrameUpdate(`offset_${axis}`, Number(event.target.value)));
            }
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
              scheduleFrameUpdate("h", -dx / window.innerWidth * 20, true);
              scheduleFrameUpdate("v", dy / window.innerHeight * 20, true);
            });
            scene.addEventListener("pointerup", () => { last = null; });
            scene.addEventListener("pointercancel", () => { last = null; });
            scene.addEventListener("wheel", (event) => {
              event.preventDefault();
              scheduleFrameUpdate("zoom_by", event.deltaY / window.innerHeight * 2, true);
            }, { passive: false });
          }
          """,
          %{pid: self()}
        )

        draw(state)
      else
        _ -> state
      end

    {:noreply, state}
  end

  @impl true
  def handle_cast(%{"action" => "add", "kind" => kind, "axis" => axis}, state),
    do: add_element(state, kind, axis)

  def handle_cast(%{"action" => "add", "kind" => kind}, state), do: add_element(state, kind, "z")

  def handle_cast(%{"action" => "frame"} = frame, state) do
    camera = state.camera
    h = number_or(frame["h"], 0.0)
    v = number_or(frame["v"], 0.0)
    radius = number_or(frame["radius"], camera.radius)
    zoom_by = number_or(frame["zoom_by"], 0.0)

    camera = %{
      camera
      | yaw: camera.yaw + h * 0.5,
        pitch: clamp(camera.pitch + v * 0.5, -:math.pi() / 2.05, :math.pi() / 2.05),
        radius: clamp(radius * :math.exp(zoom_by), 1, 100)
    }

    point_cloud_color = color_or(frame["point_cloud_color"], state.point_cloud_color)
    vector_field_color = color_or(frame["vector_field_color"], state.vector_field_color)

    offset =
      Enum.reduce(["x", "y", "z"], state.point_cloud_offset, fn axis, offset ->
        case frame["offset_#{axis}"] do
          value when is_number(value) ->
            put_elem(offset, axis_index(axis), value)

          _ ->
            offset
        end
      end)

    update(%{
      state
      | camera: camera,
        point_cloud_offset: offset,
        point_cloud_color: point_cloud_color,
        vector_field_color: vector_field_color
    })
  end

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

  def handle_cast(%{"action" => "point_cloud", "value" => value}, state) when is_boolean(value),
    do: update(%{state | show_point_cloud: value})

  def handle_cast(%{"action" => "vector_field", "value" => value}, state) when is_boolean(value),
    do: update(%{state | show_vector_field: value})

  def handle_cast(%{"action" => "grid", "value" => value}, state) when is_boolean(value),
    do: update(%{state | show_grid: value})

  def handle_cast(%{"action" => "point_cloud_transform", "value" => transform}, state)
      when transform in ["sum", "meet", "gp"],
      do: update(%{state | point_cloud_transform: transform})

  def handle_cast(%{"action" => "point_cloud_offset", "axis" => axis, "value" => value}, state)
      when axis in ["x", "y", "z"] and is_number(value) do
    offset = put_elem(state.point_cloud_offset, axis_index(axis), value)
    update(%{state | point_cloud_offset: offset})
  end

  def handle_cast(%{"action" => "clear"}, state),
    do: update(%{state | elements: [], selected_index: nil})

  def handle_cast(%{"action" => "deselect"}, state),
    do: update(%{state | selected_index: nil})

  def handle_cast(%{"action" => "select", "index" => index}, state) do
    case parse_index(index, length(state.elements)) do
      {:ok, index} -> update(%{state | selected_index: index})
      :error -> {:noreply, state}
    end
  end

  def handle_cast(%{"action" => "dual", "index" => index}, state),
    do: transform_element(state, index, &CGA3.dual/1)

  def handle_cast(%{"action" => "negate", "index" => index}, state),
    do: transform_element(state, index, &CGA3.scale(-1, &1))

  def handle_cast(%{"action" => "delete", "index" => index}, state) do
    case parse_index(index, length(state.elements)) do
      {:ok, index} ->
        selected_index =
          case state.selected_index do
            ^index -> nil
            selected when is_integer(selected) and selected > index -> selected - 1
            selected -> selected
          end

        update(%{
          state
          | elements: List.delete_at(state.elements, index),
            selected_index: selected_index
        })

      :error ->
        {:noreply, state}
    end
  end

  def handle_cast(%{"action" => "apply", "result" => result}, state)
      when result in ["sum", "meet", "gp"] do
    if state.elements == [] do
      {:noreply, state}
    else
      object =
        case result do
          "sum" -> sum_all(state.elements)
          "meet" -> meet_all(state.elements)
          "gp" -> gp_all(state.elements)
        end

      color = Enum.at(@palette, 0, "#111827")
      element = %{object: object, kind: result, params: %{}, color: color}
      update(%{state | elements: [element], selected_index: 0})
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
    object = if object, do: normalize_object(object), else: object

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
    line = CGA3.dual(line_element(axis))
    {line, %{x: 0.0, y: 0.0, z: 0.0, radius: 4.0, axis: axis}}
  end

  defp primitive("circle", {x, y, z}) do
    axis = axis_key({x, y, z})

    circle =
      case axis do
        "x" -> CGA3.new(e1p: 1.0)
        "y" -> CGA3.new(e2p: 1.0)
        _ -> CGA3.new(e3p: 1.0)
      end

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
  defp axis_index("x"), do: 0
  defp axis_index("y"), do: 1
  defp axis_index(_), do: 2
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
    state = prepare_overlay_cache(state)
    state = draw(state)
    {:noreply, state}
  end

  defp draw_key(state) do
    {
      state.camera,
      state.focus,
      state.elements,
      state.selected_index,
      state.show_sum,
      state.show_meet,
      state.show_gp,
      state.show_grid,
      state.show_point_cloud,
      state.show_vector_field,
      state.point_cloud_transform,
      state.point_cloud_offset,
      state.point_cloud_color,
      state.vector_field_color,
      state.sum_result,
      state.meet_result,
      state.gp_result,
      state.transformed_point_cloud,
      state.vector_field_cache
    }
  end

  defp draw(state) do
    key = draw_key(state)

    if key == state.draw_key do
      state
    else
      svg = render_scene(state)
      elements = render_element_list(state.elements, state.selected_index)
      details = render_selected_details(state.elements, state.selected_index)

      JS.run!(
        """
        ({ svg, elements, details, radius, count, sum, meet, gp, sumExpression, meetExpression, gpExpression, showPointCloud, showVectorField, showGrid, pointCloudTransform, pointCloudColor, vectorFieldColor }) => {
          const patchSvg = window.__popcornCanvasPatchSvg ??= (target, markup) => {
            const parsed = new DOMParser().parseFromString(`<svg xmlns="http://www.w3.org/2000/svg">${markup}</svg>`, "image/svg+xml").documentElement;
            const sameKind = (left, right) => left.nodeType === right.nodeType && (left.nodeType !== 1 || (left.namespaceURI === right.namespaceURI && left.localName === right.localName));
            const sync = (destination, source) => {
              if (destination.nodeType !== 1) {
                if (destination.nodeValue !== source.nodeValue) destination.nodeValue = source.nodeValue;
                return;
              }
              if (destination !== target) {
                for (const attribute of [...destination.attributes]) {
                  if (!source.hasAttributeNS(attribute.namespaceURI, attribute.localName)) destination.removeAttributeNode(attribute);
                }
                for (const attribute of [...source.attributes]) {
                  if (destination.getAttributeNS(attribute.namespaceURI, attribute.localName) !== attribute.value) {
                    destination.setAttributeNS(attribute.namespaceURI, attribute.name, attribute.value);
                  }
                }
              }
              let cursor = destination.firstChild;
              for (const desired of [...source.childNodes]) {
                let node = cursor;
                if (!node || !sameKind(node, desired)) {
                  let candidate = node?.nextSibling ?? null;
                  while (candidate && !sameKind(candidate, desired)) candidate = candidate.nextSibling;
                  if (candidate) {
                    destination.insertBefore(candidate, node);
                    node = candidate;
                  } else {
                    node = document.importNode(desired, false);
                    destination.insertBefore(node, cursor);
                  }
                }
                sync(node, desired);
                cursor = node.nextSibling;
              }
              while (cursor) {
                const next = cursor.nextSibling;
                destination.removeChild(cursor);
                cursor = next;
              }
            };
            sync(target, parsed);
          };
          const queue = window.__popcornCanvasRenderQueue ??= { queued: false, value: null };
          queue.value = { svg, elements, details, radius, count, sum, meet, gp, sumExpression, meetExpression, gpExpression, showPointCloud, showVectorField, showGrid, pointCloudTransform, pointCloudColor, vectorFieldColor };
          if (queue.queued) return;
          queue.queued = true;
          requestAnimationFrame(() => {
            queue.queued = false;
            const state = queue.value;
            patchSvg(document.querySelector('#cga3-scene-content'), state.svg);
            document.querySelector('#cga3-elements').innerHTML = state.elements;
            const detailsPanel = document.querySelector('#selected-element-panel');
            detailsPanel.innerHTML = state.details;
            detailsPanel.hidden = state.details === '';
            document.querySelector('#cga3-zoom').value = state.radius;
            document.querySelector('#cga3-count').textContent = state.count;
            document.querySelector('#toggle-sum').textContent = state.sum ? 'Hide' : 'Show';
            document.querySelector('#toggle-meet').textContent = state.meet ? 'Hide' : 'Show';
            document.querySelector('#toggle-gp').textContent = state.gp ? 'Hide' : 'Show';
            document.querySelector('#sum-expression').textContent = state.sumExpression;
            document.querySelector('#meet-expression').textContent = state.meetExpression;
            document.querySelector('#gp-expression').textContent = state.gpExpression;
            document.querySelector('#toggle-point-cloud').checked = state.showPointCloud;
            document.querySelector('#toggle-vector-field').checked = state.showVectorField;
            document.querySelector('#toggle-grid').checked = state.showGrid;
            document.querySelector('#point-cloud-color').value = state.pointCloudColor;
            document.querySelector('#vector-field-color').value = state.vectorFieldColor;
            document.querySelectorAll('input[name=point-cloud-transform]').forEach((radio) => radio.checked = radio.value === state.pointCloudTransform);

          });
        }
        """,
        %{
          svg: svg,
          elements: elements,
          details: details,
          radius: state.camera.radius,
          count: length(state.elements),
          sum: state.show_sum,
          meet: state.show_meet,
          gp: state.show_gp,
          sumExpression: result_expression(state.sum_result),
          meetExpression: result_expression(state.meet_result),
          gpExpression: result_expression(state.gp_result),
          showPointCloud: state.show_point_cloud,
          showVectorField: state.show_vector_field,
          showGrid: state.show_grid,
          pointCloudTransform: state.point_cloud_transform,
          pointCloudColor: state.point_cloud_color,
          vectorFieldColor: state.vector_field_color
        }
      )

      %{state | draw_key: key}
    end
  end

  defp result_expression(nil), do: "—"
  defp result_expression(object), do: inspect(object, limit: :infinity)

  defp render_selected_details(elements, selected_index) do
    case selected_index && Enum.fetch(elements, selected_index) do
      {:ok, element} ->
        expression = element.object |> inspect(limit: :infinity) |> escape_html()
        params = element.params |> inspect(limit: :infinity) |> escape_html()
        kind = escape_html(element.kind)

        "<div class=\"selected-element-heading\"><h2 style=\"color:#{element.color}\">#{kind} #{selected_index + 1}</h2><button type=\"button\" data-action=\"deselect\" aria-label=\"Deselect element\">×</button></div><code>#{expression}</code><small>#{params}</small>"

      _ ->
        ""
    end
  end

  defp render_element_list(elements, selected_index) do
    elements
    |> Enum.with_index()
    |> Enum.map_join(fn {element, index} ->
      expression = element.object |> inspect(limit: :infinity) |> escape_html()
      pressed = if selected_index == index, do: "true", else: "false"

      "<div class=\"element\" style=\"--color:#{element.color}\"><button class=\"element-select\" type=\"button\" data-action=\"select\" data-index=\"#{index}\" aria-pressed=\"#{pressed}\" aria-label=\"Select #{element.kind} #{index + 1}\"><span class=\"element-info\"><span class=\"element-name\">#{element.kind} #{index + 1}</span><code class=\"element-expression\" title=\"#{expression}\">#{expression}</code></span></button><button type=\"button\" data-action=\"dual\" data-index=\"#{index}\">Dual</button><button type=\"button\" data-action=\"negate\" data-index=\"#{index}\">Negate</button><button type=\"button\" data-action=\"delete\" data-index=\"#{index}\" aria-label=\"Delete #{element.kind} #{index + 1}\">×</button></div>"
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
      if state.show_grid do
        for n <- -5..5, into: [] do
          [
            project_line(camera, {-5, n, 0}, {5, n, 0}),
            project_line(camera, {n, -5, 0}, {n, 5, 0})
          ]
        end
        |> List.flatten()
        |> Enum.reject(&is_nil/1)
      else
        []
      end

    shapes =
      state.elements
      |> Enum.with_index()
      |> Enum.flat_map(fn {element, _index} ->
        render_element(element, camera)
      end)

    results = render_results(state, camera)
    overlays = render_cloud_overlays(state, camera)

    selected_shape =
      case state.selected_index && Enum.fetch(state.elements, state.selected_index) do
        {:ok, element} ->
          fragments = element |> render_element(camera) |> List.flatten()

          if element.kind in ["point", "point_pair"] do
            Enum.map(fragments, &highlight_stroke(&1, element.color))
          else
            fragments
            |> Enum.reject(&Regex.match?(~r/\sstroke=\"none\"/, &1))
            |> Enum.map(&highlight_stroke(&1, element.color))
          end

        _ ->
          []
      end

    Enum.join(grid ++ shapes ++ results ++ overlays ++ selected_shape, "")
  end

  defp highlight_stroke(svg, color) do
    svg
    |> String.replace(~r/stroke=\"[^\"]*\"/, ~s(stroke="#{color}"))
    |> String.replace(~r/stroke-width=\"[^\"]*\"/, ~s(stroke-width="4"))
    |> String.replace(~r/\sopacity=\"[^\"]*\"/, ~s( opacity="0.35"))
  end

  defp render_element(%{kind: "circle", object: object, color: color}, camera) do
    circle = CGA3.dual(object)

    if CGA3.circle?(circle) do
      render_result_circle(camera, CGA3.circle_parameters(circle), color)
    else
      render_operation(object, color, camera)
    end
  rescue
    _ -> render_operation(object, color, camera)
  end

  defp render_element(%{object: object, color: color}, camera),
    do: render_operation(object, color, camera)

  defp render_sphere(p, camera, color, imaginary?) do
    fill_opacity = if imaginary?, do: "0.035", else: "0.12"
    stroke_opacity = if imaginary?, do: "0.65", else: "0.55"
    fill = sphere_camera_fill(p, camera, color, fill_opacity)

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
            stroke_opacity,
            imaginary?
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
          "0.65",
          imaginary?
        )
      end

    fill ++ latitudes ++ longitudes
  end

  defp render_results(state, camera) do
    [
      {state.show_sum, state.sum_result, "#7c3aed"},
      {state.show_meet, state.meet_result, "#dc2626"},
      {state.show_gp, state.gp_result, "#0891b2"}
    ]
    |> Enum.flat_map(fn
      {true, object, color} when length(state.elements) >= 2 ->
        render_operation(object, color, camera)

      _ ->
        []
    end)
  end

  defp prepare_overlay_cache(state) do
    element_key = Enum.map(state.elements, & &1.object)

    state =
      if state.algebra_cache_key == element_key do
        state
      else
        %{
          state
          | algebra_cache_key: element_key,
            sum_result: sum_all(state.elements),
            meet_result: meet_all(state.elements),
            gp_result: gp_all(state.elements),
            overlay_operation_key: nil,
            transformed_point_cloud_key: nil,
            transformed_point_cloud: [],
            vector_field_cache_key: nil,
            vector_field_cache: []
        }
      end

    operation_key = {state.point_cloud_transform, element_key}

    state =
      if state.overlay_operation_key == operation_key do
        state
      else
        %{
          state
          | overlay_operation_key: operation_key,
            overlay_transform: point_cloud_transform(state),
            transformed_point_cloud_key: nil,
            transformed_point_cloud: [],
            vector_field_cache_key: nil,
            vector_field_cache: []
        }
      end

    cloud_key = {operation_key, state.point_cloud_offset}

    state =
      if state.show_point_cloud and state.transformed_point_cloud_key != cloud_key do
        points = Enum.map(state.point_cloud_points, &offset_point(&1, state.point_cloud_offset))

        transformed =
          if CGA3.zero?(state.overlay_transform) do
            []
          else
            Enum.flat_map(points, fn point ->
              case transformed_point(point, state.overlay_transform) do
                nil -> []
                coords -> [coords]
              end
            end)
          end

        %{state | transformed_point_cloud_key: cloud_key, transformed_point_cloud: transformed}
      else
        state
      end

    state =
      if state.show_vector_field and state.vector_field_cache_key != operation_key do
        trajectories =
          vector_field_trajectories(state.overlay_transform, state.vector_field_points)

        %{state | vector_field_cache_key: operation_key, vector_field_cache: trajectories}
      else
        state
      end

    state
  end

  defp render_cloud_overlays(state, camera) do
    cloud =
      if state.show_point_cloud do
        original_points =
          Enum.map(state.point_cloud_points, &offset_point(&1, state.point_cloud_offset))

        render_cloud_points(original_points, camera, state.point_cloud_color, "0.65") ++
          render_cloud_points(
            state.transformed_point_cloud,
            camera,
            state.point_cloud_color,
            "0.55"
          )
      else
        []
      end

    cloud ++
      if(state.show_vector_field,
        do: render_vector_field(state.vector_field_cache, camera, state.vector_field_color),
        else: []
      )
  end

  defp render_cloud_points(points, camera, color, opacity) do
    Enum.flat_map(points, fn point ->
      case project(camera, point) do
        nil ->
          []

        {x, y, depth} ->
          [
            "<circle cx=\"#{fmt(x)}\" cy=\"#{fmt(y)}\" r=\"#{fmt(8 / depth)}\" fill=\"#{color}\" opacity=\"#{opacity}\" pointer-events=\"none\"/>"
          ]
      end
    end)
  end

  defp render_vector_field(trajectories, camera, color) do
    paths =
      Enum.with_index(trajectories)
      |> Enum.flat_map(fn {samples, index} ->
        projected = Enum.map(samples, &project(camera, &1))

        visible =
          projected
          |> Enum.chunk_by(&is_nil/1)
          |> Enum.filter(fn
            [{_, _, _} | _] = segment -> length(segment) >= 2
            _ -> false
          end)

        Enum.flat_map(visible, fn [{x, y, _} | rest] ->
          d =
            "M #{fmt(x)} #{fmt(y)} " <>
              Enum.map_join(rest, " ", fn {px, py, _} -> "L #{fmt(px)} #{fmt(py)}" end)

          complete = not is_nil(List.last(projected)) and length(visible) == 1
          marker = if complete, do: " marker-end=\"url(#point-cloud-arrowhead)\"", else: ""

          [
            "<path d=\"#{d}\" fill=\"none\" stroke=\"#{color}\" stroke-width=\"3\" opacity=\"0.35\" stroke-linecap=\"round\" stroke-linejoin=\"round\" vector-effect=\"non-scaling-stroke\" pointer-events=\"none\"/>",
            "<path id=\"vector-field-arrow-#{index}\" d=\"#{d}\" fill=\"none\" stroke=\"#{color}\" stroke-width=\"3\" stroke-dasharray=\"0.32 0.48\" pathLength=\"1\" stroke-linecap=\"round\" stroke-linejoin=\"round\" vector-effect=\"non-scaling-stroke\"#{marker} pointer-events=\"none\"><animate attributeName=\"stroke-dashoffset\" from=\"0\" to=\"-0.8\" dur=\"1s\" begin=\"0.35s\" repeatCount=\"indefinite\"/></path>"
          ]
        end)
      end)

    if paths == [] do
      []
    else
      [
        "<defs><marker id=\"point-cloud-arrowhead\" viewBox=\"0 0 10 10\" refX=\"8\" refY=\"5\" markerWidth=\"4\" markerHeight=\"4\" orient=\"auto-start-reverse\"><path d=\"M 0 0 L 10 5 L 0 10 z\" fill=\"#{color}\"/></marker></defs><g id=\"vector-field\" opacity=\"0.65\" pointer-events=\"none\">"
        | paths
      ] ++ ["</g>"]
    end
  end

  defp vector_field_trajectories(transform, points) do
    with false <- CGA3.zero?(transform),
         {:ok, generator} <- interpolation_generator(transform),
         false <- CGA3.zero?(generator) do
      motors =
        for step <- 0..@vector_field_segments do
          CGA3.exp(CGA3.scale(step / @vector_field_segments, generator))
        end

      points
      |> Enum.map(fn point -> Enum.map(motors, &transformed_point(point, &1)) end)
      |> Enum.filter(fn trajectory -> Enum.all?(trajectory, &(not is_nil(&1))) end)
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  defp interpolation_generator(transform) do
    if rigid_motor?(transform) do
      case CGA3.log(transform) do
        {:ok, generator} -> {:ok, generator}
        {:error, reason} -> {:error, reason}
      end
    else
      {:ok, transform}
    end
  end

  defp rigid_motor?(motor) do
    reverse = CGA3.reverse(motor)
    infinity = CGA3.new(ep: 1.0, em: 1.0)

    Enum.all?(CGA3.grades(motor), &(&1 in [0, 2, 4])) and
      coefficient_norm(CGA3.sub(CGA3.gp(motor, reverse), CGA3.one())) < 1.0e-6 and
      coefficient_norm(CGA3.sub(CGA3.gp(CGA3.gp(motor, infinity), reverse), infinity)) < 1.0e-6
  rescue
    _ -> false
  end

  defp coefficient_norm(%{data: coefficients}) when is_tuple(coefficients) do
    values = Tuple.to_list(coefficients)
    scale = Enum.reduce(values, 0.0, fn value, max -> max(abs(value), max) end)

    if scale == 0.0 do
      0.0
    else
      scale *
        :math.sqrt(Enum.reduce(values, 0.0, fn value, sum -> sum + (value / scale) ** 2 end))
    end
  end

  defp vector_field_cloud do
    half_count = 10
    golden_angle = :math.pi() * (3 - :math.sqrt(5))

    for index <- 0..(half_count - 1), reduce: [] do
      points ->
        direction_y = 1 - 2 * (index + 0.5) / half_count
        ring_radius = :math.sqrt(1 - direction_y * direction_y)
        angle = golden_angle * index
        radius = 3.0 * :math.pow((index + 0.5) / half_count, 1 / 3)
        x = radius * ring_radius * :math.cos(angle)
        y = radius * direction_y
        z = radius * ring_radius * :math.sin(angle)
        [{x, y, z}, {-x, -y, -z} | points]
    end
    |> Enum.reverse()
  end

  defp letter_point_cloud do
    strokes = [
      {{-1.8, -2.0}, {-1.8, 2.0}, 12},
      {{-1.8, 2.0}, {1.8, 2.0}, 12},
      {{-1.8, 0.0}, {0.8, 0.0}, 9}
    ]

    Enum.flat_map(strokes, fn {{x1, y1}, {x2, y2}, count} ->
      for depth <- [0.25, 0.0, 0.25], step <- 0..(count - 1) do
        t = step / (count - 1)
        {3.0 + depth, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t}
      end
    end)
  end

  defp offset_point({x, y, z}, {offset_x, offset_y, offset_z}),
    do: {x + offset_x, y + offset_y, z + offset_z}

  defp transformed_point({x, y, z}, transform) do
    CGA3.point(x, y, z)
    |> then(&CGA3.transform(&1, transform))
    |> CGA3.point_coordinates()
  rescue
    _ -> nil
  end

  defp point_cloud_transform(state) do
    case state.point_cloud_transform do
      "sum" -> state.sum_result
      "meet" -> state.meet_result
      _ -> state.gp_result
    end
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
            render_sphere(%{x: x, y: y, z: z, radius: radius}, camera, color, false)

          {:sphere, {:imag, {x, y, z}, radius}} ->
            render_sphere(%{x: x, y: y, z: z, radius: radius}, camera, color, true)

          {:sphere, {:tangent, {x, y, z}, _radius}} ->
            render_result_point(camera, {x, y, z}, color)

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

  defp sum_all(elements) do
    if Enum.all?(elements, &CGA3.point?(&1.object)) do
      {x, y, z} =
        Enum.reduce(elements, {0.0, 0.0, 0.0}, fn element, {sum_x, sum_y, sum_z} ->
          {point_x, point_y, point_z} = CGA3.point_coordinates(element.object)
          {sum_x + point_x, sum_y + point_y, sum_z + point_z}
        end)

      count = length(elements)
      CGA3.point(x / count, y / count, z / count)
    else
      [first | rest] = elements
      first = normalize_for_sum(first.object)
      Enum.reduce(rest, first, fn item, acc -> CGA3.add(acc, normalize_for_sum(item.object)) end)
    end
  end

  defp normalize_object(object) do
    case CGA3.normalize(object) do
      {:ok, normalized} -> normalized
      :error -> object
    end
  end

  defp normalize_for_sum(object), do: normalize_object(object)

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

  defp sphere_path(points, _center, camera, color, width, opacity, imaginary?) do
    paths = projected_path(points, camera, color, "none", width, opacity)

    if imaginary? do
      Enum.map(
        paths,
        &String.replace(&1, "vector-effect=", ~s(stroke-dasharray="5 3" vector-effect=))
      )
    else
      paths
    end
  end

  defp projected_polygon(points, {eye, right, up, forward}, color, opacity) do
    camera_points =
      Enum.map(points, fn point ->
        delta =
          {elem(point, 0) - elem(eye, 0), elem(point, 1) - elem(eye, 1),
           elem(point, 2) - elem(eye, 2)}

        {dot(delta, right), dot(delta, up), dot(delta, forward)}
      end)

    clipped =
      Enum.reduce(
        [
          fn {_x, _y, z} -> z - 0.05 end,
          fn {x, _y, z} -> z - x end,
          fn {x, _y, z} -> z + x end,
          fn {_x, y, z} -> z - y end,
          fn {_x, y, z} -> z + y end
        ],
        camera_points,
        &clip_polygon(&2, &1)
      )

    if length(clipped) >= 3 do
      coordinates =
        Enum.map_join(clipped, " ", fn {x, y, z} ->
          "#{fmt(100 * x / z)},#{fmt(-100 * y / z)}"
        end)

      [
        "<polygon points=\"#{coordinates}\" fill=\"#{color}\" fill-opacity=\"#{opacity}\" stroke=\"none\" stroke-linejoin=\"round\" pointer-events=\"none\"/>"
      ]
    else
      []
    end
  end

  defp clip_polygon([], _plane), do: []

  defp clip_polygon(points, plane) do
    previous = List.last(points)
    previous_value = plane.(previous)

    {clipped, _previous, _previous_value} =
      Enum.reduce(points, {[], previous, previous_value}, fn current,
                                                             {output, previous, previous_value} ->
        current_value = plane.(current)
        previous_inside? = previous_value >= 0
        current_inside? = current_value >= 0

        output =
          cond do
            previous_inside? and current_inside? ->
              output ++ [current]

            previous_inside? ->
              output ++ [polygon_intersection(previous, current, previous_value, current_value)]

            current_inside? ->
              output ++
                [polygon_intersection(previous, current, previous_value, current_value), current]

            true ->
              output
          end

        {output, current, current_value}
      end)

    clipped
  end

  defp polygon_intersection({x1, y1, z1}, {x2, y2, z2}, value1, value2) do
    t = value1 / (value1 - value2)
    {x1 + (x2 - x1) * t, y1 + (y2 - y1) * t, z1 + (z2 - z1) * t}
  end

  defp sphere_camera_fill(p, {eye, right, up, forward}, color, opacity) do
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
            "<ellipse cx=\"#{fmt(x)}\" cy=\"#{fmt(y)}\" rx=\"#{fmt(radius_a)}\" ry=\"#{fmt(radius_b)}\" transform=\"rotate(#{fmt(angle)} #{fmt(x)} #{fmt(y)})\" fill=\"#{color}\" fill-opacity=\"#{opacity}\" stroke=\"none\" pointer-events=\"none\"/>"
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
        "<path d=\"#{path}\" fill=\"#{fill}\" stroke=\"#{stroke}\" stroke-width=\"#{width}\" stroke-linejoin=\"round\" opacity=\"#{opacity}\" vector-effect=\"non-scaling-stroke\"/>"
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

  defp number_or(value, _default) when is_number(value), do: value
  defp number_or(_, default), do: default

  defp color_or(value, fallback) when is_binary(value) do
    if Regex.match?(~r/^#[0-9A-Fa-f]{6}$/, value), do: value, else: fallback
  end

  defp color_or(_, fallback), do: fallback

  defp clamp(value, minimum, maximum), do: max(minimum, min(maximum, value))
end
