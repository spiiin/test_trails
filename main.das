require engine.core


enum TrailMode {
    GhostCopies
    RenderTargetAccum
}

var triangleNode : NodeId
var sceneCameraNode : NodeId
var sceneBlitNode : NodeId
var feedbackQuadNode : NodeId
var trianglePos = float2(0)
var triangleAngle = PI * 0.5

var speed = float2(0)
let maxSpeed = 1.5
let accelerationForward = 3.
let accelerationBackward = 1.
let deceleration = 0.5
let angularVel = PI
let sceneOrthoSize = 10f

let TRAIL_GHOST_COUNT = 32
let TRAIL_LIFETIME = 0.45f
let TRAIL_SPAWN_INTERVAL = 0.025f
let TRAIL_MIN_MOVE = 0.04f
let TRAIL_RT_FADE = 0.999f
let TRAIL_FEEDBACK_RENDER_ORDER = -100
let TRAIL_TRIANGLE_RENDER_ORDER = 100

var trailMode = TrailMode.GhostCopies
var trailRtA : TextureId
var trailRtB : TextureId
var trailRtWriteIsA = true
var feedbackMaterialId : MaterialId

var trailGhostNodes : array<NodeId>
var trailGhostAges : array<float>
var trailGhostActive : array<bool>
var trailSpawnTimer = 0.
var lastTrailSpawnPos = float2(0)
var prevTrianglePos = float2(0)
var prevTriangleAngle = PI * 0.5


def get_scene_quad_scale() : float3 {
    let res = get_resolution()
    let aspect = (res.y > 0 ? float(res.x) / float(res.y) : 1.)
    // QUAD_MESH is 2x2 units; orthographicSize is half of the visible height
    return float3(sceneOrthoSize * aspect, sceneOrthoSize, 1.)
}


def make_feedback_material(diffuseTex : TextureId) : MaterialImport {
    return MaterialImport(
        shaderName = "standard_unlit_shader",
        diffuse = diffuseTex,
        transparencyMode = TransparencyMode.Translucent,
        faceCullMode = FaceCullMode.None,
        properties = MaterialProperties("renderOrder", TRAIL_FEEDBACK_RENDER_ORDER)
    )
}


def get_trail_rt_read() : TextureId {
    return trailRtWriteIsA ? trailRtB : trailRtA
}


def get_trail_rt_write() : TextureId {
    return trailRtWriteIsA ? trailRtA : trailRtB
}


def init_input() {
    add_and_activate_action_set("input", {
        "acceleration" => Action(
            axisActions = AxisAction(
                keyboardAxis = [KeyboardBtnAxisInput(negativeIdx=KeyCode.Down, positiveIdx=KeyCode.Up), KeyboardBtnAxisInput(negativeIdx=KeyCode.S, positiveIdx=KeyCode.W)],
                stickAxis = [GamepadAxisInput(idx=GamepadAxis.LThumbV)]
            )
        ),
        "rotation" => Action(
            axisActions = AxisAction(
                keyboardAxis = [KeyboardBtnAxisInput(negativeIdx=KeyCode.Left, positiveIdx=KeyCode.Right), KeyboardBtnAxisInput(negativeIdx=KeyCode.A, positiveIdx=KeyCode.D)],
                stickAxis = [GamepadAxisInput(idx=GamepadAxis.LThumbH)]
            )
        )
    })
}


def update_input() {
    let dt = get_delta_time()
    if (length_sq(speed) < maxSpeed * maxSpeed) {
        let axis = get_action_axis("acceleration")
        if (axis > 0.) {
            speed += angle_to_direction(triangleAngle) * accelerationForward * axis * dt
        }
        if (axis < 0.) {
            speed -= angle_to_direction(triangleAngle) * accelerationBackward * -axis * dt
        }
    }
    if (length_sq(speed) > 0.) {
        speed = normalize(speed) * (length(speed) - deceleration * dt)
    }
    if (length_sq(speed) > maxSpeed * maxSpeed) {
        speed = normalize(speed) * maxSpeed
    }
    trianglePos += speed * dt

    let dAngle = angularVel * dt
    triangleAngle -= get_action_axis("rotation") * dAngle
}


def init_trail_pool(meshId : MeshId; materialId : MaterialId) {
    for (i in range(TRAIL_GHOST_COUNT)) {
        let ghostNode = create_node(NodeData(name = "trail_{i}", scale = float3(0.5)))
        add_component(ghostNode, new Mesh(
            meshId = meshId,
            materialId = materialId,
            visibility = MeshVisibility.Camera0
        ))
        ghostNode.isActive = false
        push(trailGhostNodes, ghostNode)
        push(trailGhostAges, 0.)
        push(trailGhostActive, false)
    }
}


def clear_ghost_trail() {
    for (i in range(TRAIL_GHOST_COUNT)) {
        trailGhostActive[i] = false
        trailGhostNodes[i].isActive = false
    }
    trailSpawnTimer = 0.
}


def spawn_trail_ghost(pos : float2; angle : float) {
    var slotIdx = -1
    var oldestAge = -1.
    for (i in range(TRAIL_GHOST_COUNT)) {
        if (!trailGhostActive[i]) {
            slotIdx = i
            break
        }
        if (trailGhostAges[i] > oldestAge) {
            oldestAge = trailGhostAges[i]
            slotIdx = i
        }
    }
    if (slotIdx < 0) {
        return
    }

    trailGhostActive[slotIdx] = true
    trailGhostAges[slotIdx] = 0.
    let ghostNode = trailGhostNodes[slotIdx]
    ghostNode.isActive = true
    ghostNode.localPosition = float3(pos, 0.)
    ghostNode.localRotation = quat4(FORWARD, angle - PI * 0.5)
    ghostNode?.Mesh.color = float4(1, 1, 1, 1)
}


def update_ghost_trail(dt : float) {
    let moving = length_sq(speed) > 0.01
    if (moving) {
        trailSpawnTimer += dt
        let movedFromLastSpawn = length_sq(trianglePos - lastTrailSpawnPos) >= TRAIL_MIN_MOVE * TRAIL_MIN_MOVE
        if (trailSpawnTimer >= TRAIL_SPAWN_INTERVAL && movedFromLastSpawn) {
            spawn_trail_ghost(prevTrianglePos, prevTriangleAngle)
            lastTrailSpawnPos = trianglePos
            trailSpawnTimer = 0.
        }
    }

    for (i in range(TRAIL_GHOST_COUNT)) {
        if (!trailGhostActive[i]) {
            continue
        }
        trailGhostAges[i] += dt
        let lifeT = trailGhostAges[i] / TRAIL_LIFETIME
        if (lifeT >= 1.) {
            trailGhostActive[i] = false
            trailGhostNodes[i].isActive = false
        } else {
            let alpha = 1. - lifeT
            trailGhostNodes[i]?.Mesh.color = float4(1, 1, 1, alpha)
        }
    }
}


def setup_rt_trail_render() {
    let rtWrite = get_trail_rt_write()
    update_material(feedbackMaterialId, make_feedback_material(get_trail_rt_read()))
    feedbackQuadNode.localScale = get_scene_quad_scale()
    feedbackQuadNode?.Mesh.color = float4(1, 1, 1, TRAIL_RT_FADE)

    get_component(sceneCameraNode) $(var sceneCamComp : Camera?) {
        sceneCamComp.renderTargetId = rtWrite
    }
    sceneBlitNode?.UIImage.textureId = rtWrite
}


def apply_trail_mode() {
    let ghostMode = (trailMode == TrailMode.GhostCopies)
    feedbackQuadNode.isActive = !ghostMode

    if (ghostMode) {
        clear_ghost_trail()
        get_component(sceneCameraNode) $(var sceneCamComp : Camera?) {
            sceneCamComp.renderTargetId = trailRtA
        }
        sceneBlitNode?.UIImage.textureId = trailRtA
    } else {
        clear_ghost_trail()
        trailRtWriteIsA = true
        setup_rt_trail_render()
    }
}


def on_select_ghost_trail_mode() {
    if (trailMode == TrailMode.GhostCopies) {
        return
    }
    trailMode = TrailMode.GhostCopies
    apply_trail_mode()
}


def on_select_rt_trail_mode() {
    if (trailMode == TrailMode.RenderTargetAccum) {
        return
    }
    trailMode = TrailMode.RenderTargetAccum
    apply_trail_mode()
}


def setup_display(res : int2; sceneRt : TextureId) {
    let uiCanvas = create_node(NodeData(name = "display_canvas"))
    add_component(uiCanvas, new UICanvas(screenMode = ScreenMode.Fullscreen, size = float2(res)))
    uiCanvas?.UIFrame.size = float2(res)

    sceneBlitNode = create_node(NodeData(name = "scene_blit", parent = uiCanvas))
    add_component(sceneBlitNode, new UIImage(textureId = sceneRt, size = float2(res)))
    add_anchor(sceneBlitNode, MIDDLE_CENTER_ANCHOR)
    set_frame_pivot(sceneBlitNode, float2(0.5, 0.5))

    var controlButtons : array<NodeId>
    push(controlButtons, button("Ghosts", @() { on_select_ghost_trail_mode(); }))
    push(controlButtons, button("RT trail", @() { on_select_rt_trail_mode(); }))
    let controlsPanel = hbox(controlButtons) |> set_spacing(10.0) |> set_padding(float4(16, 16, 16, 16))
    controlsPanel.set_parent(uiCanvas, AddChildStrategy.KeepLocalTransform)
    add_anchor(controlsPanel, TOP_LEFT_ANCHOR)
    set_frame_pivot(controlsPanel, float2(0, 0))

    let displayCam = create_node(NodeData(name = "display_camera"))
    add_component(displayCam, new Camera(layerIdx = 1))
}


def setup_render_to_texture(sceneCam : NodeId) {
    let res = get_resolution()
    trailRtA = create_render_target(res.x, res.y, TextureDeclaration(
        filter = TextureFilter.Bilinear,
        generateMipLevels = false,
        addressing = TextureAddress.Clamp
    ))
    trailRtB = create_render_target(res.x, res.y, TextureDeclaration(
        filter = TextureFilter.Bilinear,
        generateMipLevels = false,
        addressing = TextureAddress.Clamp
    ))

    get_component(sceneCam) $(var sceneCamComp : Camera?) {
        sceneCamComp.renderTargetId = trailRtA
    }

    setup_display(res, trailRtA)
}


def setup_feedback_quad() {
    feedbackMaterialId = create_material(
        make_feedback_material(trailRtB),
        MaterialReusePolicy.AlwaysCreateNew
    )
    feedbackQuadNode = create_node(NodeData(
        name = "trail_feedback_quad",
        position = float3(0, 0, -1.0),
        scale = get_scene_quad_scale()
    ))
    add_component(feedbackQuadNode, new Mesh(
        meshId = QUAD_MESH_ID,
        materialId = feedbackMaterialId,
        visibility = MeshVisibility.Camera0
    ))
    feedbackQuadNode.isActive = false
}


[export]
def on_initialize() {
    show_mouse_cursor(true)

    let quadMesh = QUAD_MESH_ID

    sceneCameraNode = create_node(NodeData(name = "scene_camera", position = float3(0, 0, -5)))
    add_component(sceneCameraNode, new Camera(
        orthographic = true,
        orthographicSize = sceneOrthoSize,
        layerIdx = 0,
        backgroundColor = float3(0)
    ))

    setup_render_to_texture(sceneCameraNode)
    setup_feedback_quad()

    let triangleTexture = request_texture("assets/basic_triangle.png")
    let triangleMaterial = create_material(MaterialImport(
        shaderName = "standard_unlit_shader",
        diffuse = triangleTexture,
        transparencyMode = TransparencyMode.Translucent,
        faceCullMode = FaceCullMode.None,
        properties = MaterialProperties("renderOrder", TRAIL_TRIANGLE_RENDER_ORDER)
    ))
    triangleNode = create_node(NodeData(name = "triangle", position = float3(0, 0, 0.1), scale = float3(0.5)))
    add_component(triangleNode, new Mesh(
        meshId = quadMesh,
        materialId = triangleMaterial,
        visibility = MeshVisibility.Camera0
    ))

    init_trail_pool(quadMesh, triangleMaterial)

    prevTrianglePos = trianglePos
    prevTriangleAngle = triangleAngle
    lastTrailSpawnPos = trianglePos

    init_input()
    apply_trail_mode()
}


[export]
def on_update() {
    update_input()

    if (trailMode == TrailMode.GhostCopies) {
        update_ghost_trail(get_delta_time())
    }

    triangleNode.localPosition = float3(trianglePos, 0.1)
    triangleNode.localRotation = quat4(FORWARD, triangleAngle - PI * 0.5)
    if (trailMode == TrailMode.RenderTargetAccum) {
        triangleNode?.Mesh.color = float4(1, 1, 1, 1)
        setup_rt_trail_render()
    }

    prevTrianglePos = trianglePos
    prevTriangleAngle = triangleAngle

    if (trailMode == TrailMode.RenderTargetAccum) {
        trailRtWriteIsA = !trailRtWriteIsA
    }
}
