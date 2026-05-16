require engine.core


var triangleNode : NodeId
var sceneCameraNode : NodeId
var trianglePos = float2(0)
var triangleAngle = PI * 0.5

var speed = float2(0)
let maxSpeed = 1.5
let accelerationForward = 3.
let accelerationBackward = 1.
let deceleration = 0.5
let angularVel = PI

let TRAIL_GHOST_COUNT = 32
let TRAIL_LIFETIME = 0.45f
let TRAIL_SPAWN_INTERVAL = 0.025f
let TRAIL_MIN_MOVE = 0.04f

var trailGhostNodes : array<NodeId>
var trailGhostAges : array<float>
var trailGhostActive : array<bool>
var trailSpawnTimer = 0.
var lastTrailSpawnPos = float2(0)
var prevTrianglePos = float2(0)
var prevTriangleAngle = PI * 0.5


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


def update_trail(dt : float) {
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


def setup_render_to_texture(sceneCam : NodeId) {
    let res = get_resolution()
    let sceneRt = create_render_target(res.x, res.y, TextureDeclaration(
        filter = TextureFilter.Bilinear,
        generateMipLevels = false,
        addressing = TextureAddress.Clamp
    ))

    get_component(sceneCam) $(var sceneCamComp : Camera?) {
        sceneCamComp.renderTargetId = sceneRt
    }

    let uiCanvas = create_node(NodeData(name = "display_canvas"))
    add_component(uiCanvas, new UICanvas(screenMode = ScreenMode.Fullscreen, size = float2(res)))
    uiCanvas?.UIFrame.size = float2(res)

    let blitNode = create_node(NodeData(name = "scene_blit", parent = uiCanvas))
    add_component(blitNode, new UIImage(textureId = sceneRt, size = float2(res)))
    add_anchor(blitNode, MIDDLE_CENTER_ANCHOR)
    set_frame_pivot(blitNode, float2(0.5, 0.5))

    let displayCam = create_node(NodeData(name = "display_camera"))
    add_component(displayCam, new Camera(layerIdx = 1))
}


[export]
def on_initialize() {
    let quadMesh = QUAD_MESH_ID
    triangleNode = create_node(NodeData(name = "triangle", position = ZERO, scale = float3(0.5)))
    let triangleTexture = request_texture("assets/basic_triangle.png")
    let triangleMaterial = create_material(MaterialImport(
        shaderName = "standard_unlit_shader",
        diffuse = triangleTexture,
        transparencyMode = TransparencyMode.Translucent,
        faceCullMode = FaceCullMode.None
    ))
    add_component(triangleNode, new Mesh(
        meshId = quadMesh,
        materialId = triangleMaterial,
        visibility = MeshVisibility.Camera0
    ))

    sceneCameraNode = create_node(NodeData(name = "scene_camera", position = float3(0, 0, -5)))
    add_component(sceneCameraNode, new Camera(
        orthographic = true,
        orthographicSize = 10f,
        layerIdx = 0
    ))

    setup_render_to_texture(sceneCameraNode)
    init_trail_pool(quadMesh, triangleMaterial)

    prevTrianglePos = trianglePos
    prevTriangleAngle = triangleAngle
    lastTrailSpawnPos = trianglePos

    init_input()
}


[export]
def on_update() {
    update_input()
    update_trail(get_delta_time())

    triangleNode.localPosition = float3(trianglePos, 0.)
    triangleNode.localRotation = quat4(FORWARD, triangleAngle - PI * 0.5)

    prevTrianglePos = trianglePos
    prevTriangleAngle = triangleAngle
}
