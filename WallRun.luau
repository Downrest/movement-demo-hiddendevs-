local UIS = game:GetService("UserInputService")

local module = {}

local movementHandler = script.Parent.Parent
local config = require(movementHandler:WaitForChild("Config"))
local animatorModule = require(movementHandler:WaitForChild("Animator"))
local sharedFolder = movementHandler:WaitForChild("Shared")
local sharedData = require(sharedFolder:WaitForChild("SharedData"))
local helper = require(sharedFolder:WaitForChild("HelperFunctions"))

local camera = workspace.CurrentCamera

-- public table, can be used by other scripts / movesets
module.WallRunData = {
	--[[
		STATUS BOOLEANS
	]]
	
	IsWallRunning = false:: boolean;
	
	--[[
		STAMINA
	]]
	
	_staminaAdd = 0:: number; -- use module.AddStamina()
	Stamina = config.Movesets.WallRun.MaxStamina:: number;
	
	--[[
		RAY + WALLRUN PROPERTIES
	]]
	
	CollidedRay = nil:: RaycastResult?;
	CollidedRayDirection = nil:: Vector3?;
	--[[
		ray to surface axis, where the player will be offseted from 
		to avoid player being inside ray.Position
	]]
	CollidedRayToSurfaceAxis = nil:: Vector3?;
	--[[
		-1 is leftside (player wallrunning on left surface)
		1 is rightside (player wallrunning on right surface)
		0 is upwards (player wallrunning upwards)
	]]
	RunningDirection = nil:: number?;
	-- front axis, where the player is facing towards
	RunningDirectionFrontAxis = nil:: Vector3?;
	-- locking movement to a specific axis on wallrun
	RunningDirectionLockVector = nil:: Vector3?;
	-- locking orientation to a specific axis on wallrun
	RunningDirectionOrientation = nil:: CFrame?;
	
	--[[
		TIMING VARIABLES, usually for bug avoidance + timing constraint changes
	]]
	
	ElapsedSinceStart = nil:: number?;
	ElapsedSinceEnd = os.clock():: number?; -- time since end of / attempted wallrun
	ElapsedSinceLastJump = nil:: number?;
	-- debounce; true by default to initialize ElapsedSinceLastJump
	JumpInputResponded = true:: boolean?; 
	-- for initialization before wallrun
	IsFirstStepAtStart = false:: boolean?; 
	
	--[[
		PREVIOUS VARIABLES, for debounces
	]]
	
	WasJumping = false:: boolean;
	DidBounceMove = true:: boolean; -- true by default to initialize wallrun as first move
}

--[[
	Increments current stamina with given number, which is then processed by module.Step(). 
	
	This interacts with _staminaAdd.
]]
function module.AddStamina(staminaIncreasePerSecond: number)
	module.WallRunData._staminaAdd += staminaIncreasePerSecond
end

--[[
	Ran every RunService step
]]
function module.Step(deltaTime)
	local char = sharedData.Character
	local hum = sharedData.Humanoid
	local HRP = sharedData.HRP
	local HRPCFrame = HRP.CFrame
	local hrpAttachment = sharedData.HRPAttachment
	local rayParams = sharedData.RayParams
	
	local positionAlign = sharedData.PositionAlign
	local orientationAlign = sharedData.OrientationAlign
	
	local currentOsClock = os.clock()
	-- used for wallrunning upwards
	local isCameraLookingUp = camera.CFrame.LookVector:Dot(Vector3.new(0, 1, 0)) > .9
	
	--[[
		LOCAL AXIS RAYCASTS
			based on HRP's CFrame, used for wallrun collision
	]]
	
	--[[
		frontRay, to check for onward collisions and
		stop a wallrun if facing a wall / obstacle
		
		OR for wallrunning upwards
	]]
	local frontRay = workspace:Raycast(
		HRP.Position, 
		HRP.CFrame.LookVector.Unit * (isCameraLookingUp and 6 or 2), 
		rayParams
	)
	--[[
		bottomRay, to prevent wallruns too close to the ground (<=7 studs)
	]]
	local bottomRay = workspace:Raycast(
		HRP.Position, 
		-HRP.CFrame.UpVector.Unit * 7, 
		rayParams
	)
	--[[
		sideRay, used to check if wallrun can be done
		
		either leftside or rightside, 2 studs on each side of HRP
		returns the closest of the two rays
	]]
	local leftRay = workspace:Raycast(
		HRP.Position + (HRP.CFrame.UpVector.Unit * 2), 
		-HRP.CFrame.RightVector.Unit * 4, 
		rayParams
	)
	local rightRay = workspace:Raycast(
		HRP.Position + (HRP.CFrame.UpVector.Unit * 2), 
		HRP.CFrame.RightVector.Unit * 4, 
		rayParams
	)
	local sideRay = helper.ReturnClosestSuccessfulRay(leftRay, rightRay)
		
	--[[
		RAYCAST PROCESSING & VALIDATION
			first process the local axis raycasts (by doing global axis raycasts)
		
			if not valid, prevent wallrun code (and do bounce move if applicable)
			if valid, either continue wallrun or start wallrun + value initialization
	]]
	
	local shouldReturn = false
	
	-- currently wallrunning
	if module.WallRunData.IsWallRunning then
		--[[
			RAYCAST PROCESSING (DURING WALLRUNNING),
			
			the module.WallRunData.CollidedRayDirection set on initialization
			will be sustained here
		]]
		
		if module.WallRunData.RunningDirection == 0 then
			module.WallRunData.CollidedRay = workspace:Raycast(
				HRP.Position,
				module.WallRunData.CollidedRayDirection * 5, 
				rayParams
			)
		else
			module.WallRunData.CollidedRay = sideRay
			
			if module.WallRunData.CollidedRay then
				module.WallRunData.CollidedRayDirection = (sideRay.Position - HRP.Position).Unit
			end
		end
			
		--[[
			isPressingMovementKey, check if pressing movement code
			
			W + the movement key correlating to what side the player
			is running on (eg D for rightside wall)
		]]
		local isPressingMovementKey = true -- checks if player is still pressing movement keys
		if module.WallRunData.RunningDirection == 1 then -- rightside (KeyCode.D)
			if not UIS:IsKeyDown(Enum.KeyCode.W) and not UIS:IsKeyDown(Enum.KeyCode.D) then
				isPressingMovementKey = false
			end
		elseif module.WallRunData.RunningDirection == -1 then -- leftside (Keycode.A)
			if not UIS:IsKeyDown(Enum.KeyCode.W) and not UIS:IsKeyDown(Enum.KeyCode.A) then
				isPressingMovementKey = false
			end
		elseif module.WallRunData.RunningDirection == 0 then -- leftside (Keycode.A)
			if not UIS:IsKeyDown(Enum.KeyCode.W) then
				isPressingMovementKey = false
			end
		end

		--[[
			elapsedStartTime, used to avoid on-start wallrun glitches such as:
				(not sideRay) being unexpectedly true because
				the enabling of orientationAlign constraint can twist
				HRP beyond the sideRay's reach for a very short amount of time (~0.1 seconds)
		]]
		local elapsedStartTime = (os.clock() - module.WallRunData.ElapsedSinceStart)

		--[[
			hasJumped, checks if player has pressed jump (therefore leaving wallrun)
		]]
		local IsPressingJumpKey = UIS:IsKeyDown(Enum.KeyCode.Space)
		local hasJumped = IsPressingJumpKey 
			and (elapsedStartTime > .2)

		--[[
			isPressingSprintKey, checks if player has pressed sprint
		]]
		local isPressingSprintKey = UIS:IsKeyDown(config.Keybinds.Sprint)

		--[[
			noCurrentRay, checks if there is no ray (therefore no wall run)
		]]
		local noCurrentRay = not module.WallRunData.CollidedRay
			and (elapsedStartTime > .2)  

		-- if return conditions met
		if 
			not isPressingMovementKey
			or hasJumped
			or not isPressingSprintKey
			or noCurrentRay
			or module.WallRunData.Stamina <= 0

		-- cancel wallrun
		then
			-- not sprinting? remove all stamina (incase theres still stamina)
			if not isPressingSprintKey then
				module.WallRunData.Stamina = 0
			end

			-- jumping code, add onto stamina if applicable (holding sprint)
			local jumpVector = Vector3.zero
			if IsPressingJumpKey then
				-- jumping vector
				jumpVector = camera.CFrame.LookVector:Lerp(Vector3.new(0, 1, 0), .75).Unit 

				module.WallRunData.WasJumping = true
				module.WallRunData.DidBounceMove = true

				-- has to be sprinting for stamina add
				if isPressingSprintKey then
					module.AddStamina(config.Movesets.WallRun.StaminaIncreaseInFlow)
				end
			end
			
			-- animations
			for _,animation in animatorModule.WallJump do
				animatorModule.Stop(animation)
			end
			
			if jumpVector ~= Vector3.zero then
				local comboJump = {
					[0] = animatorModule.WallJump.RunningBack;
					
					[1] = animatorModule.WallJump.RunningRight;
					[-1] = animatorModule.WallJump.RunningLeft;
				}
				local sprintJump = {
					[0] = animatorModule.WallJump.Back;

					[1] = animatorModule.WallJump.Right;
					[-1] = animatorModule.WallJump.Left;
				}
				
				if sharedData.CurrentSpeed >= config.Movement.MaxComboSpeed then
					animatorModule.Play(comboJump[module.WallRunData.RunningDirection])
				else
					animatorModule.Play(sprintJump[module.WallRunData.RunningDirection])
				end
				
			else
				-- play the "midair" animation when leaving wallrun
				if module.WallRunData.RunningDirection == 1 then
					animatorModule.Play(animatorModule.WallRunning.Right)
					animatorModule.WallRunning.Right:AdjustSpeed(1)
					animatorModule.WallRunning.Right.TimePosition = 1.5
				elseif module.WallRunData.RunningDirection == -1 then
					animatorModule.Play(animatorModule.WallRunning.Left)
					animatorModule.WallRunning.Left:AdjustSpeed(1)
					animatorModule.WallRunning.Left.TimePosition = 1.5
				elseif module.WallRunData.RunningDirection == 0 then
					animatorModule.Play(animatorModule.WallRunning.Up)
					animatorModule.WallRunning.Up:AdjustSpeed(1)
					animatorModule.WallRunning.Up.TimePosition = 1.5
				end
			end

			--[[
				maintain AFTER player leaves wallrun
				
				also includes JUMP MECHANIC after wallrun
			]]
			HRP.AssemblyLinearVelocity = (module.WallRunData.RunningDirectionFrontAxis * sharedData.CurrentSpeed)
				+ (
					jumpVector 
					* config.Movesets.WallRun.WallrunJumpDistance 
					* math.max(1, (sharedData.CurrentSpeed / config.Movement.MaxSprintSpeed))
				)

			module.WallRunData.CollidedRay = nil
			module.WallRunData.CollidedRayToSurfaceAxis = nil
			module.WallRunData.CollidedRayDirection = nil
			module.WallRunData.RunningDirectionLockVector = nil
			module.WallRunData.RunningDirectionOrientation = nil
			module.WallRunData.RunningDirectionFrontAxis = nil
			module.WallRunData.RunningDirection = nil

			positionAlign.Enabled = false
			orientationAlign.Enabled = false
			hum.AutoRotate = true

			module.WallRunData.IsWallRunning = false
			module.WallRunData.IsFirstStep = true

			module.WallRunData.JumpInputResponded = true
			module.WallRunData.ElapsedSinceEnd = os.clock()
			module.WallRunData.ElapsedSinceStart = nil

			module.WallRunData.DidBounceMove = false

			shouldReturn = true
		end
		
	-- stopped / not yet wallrunning
	else
		--[[
			if:
				you havent wallrunned in a while
				and you are on the ground

			reset stamina to max
		]]
		if 
			-- on the ground and has been .2 seconds since last wallrun attempt
			bottomRay
			and (os.clock() - module.WallRunData.ElapsedSinceEnd) > .2
			and not module.WallRunData.DidBounceMove

			-- not on ground but has been 1.5 seconds since last wallrun attempt (general condition)
			or not bottomRay
			and (os.clock() - module.WallRunData.ElapsedSinceEnd) > 1.5
			and not module.WallRunData.DidBounceMove
		then
			module.WallRunData.Stamina = config.Movesets.WallRun.MaxStamina
			warn("HELLO STAMINA?")
			module.WallRunData.JumpInputResponded = true
			module.WallRunData.DidBounceMove = true
		end
		
		-- jump input via UIS.InputBegan
		local hasJumped = module.WallRunData.ElapsedSinceLastJump
			and (currentOsClock - module.WallRunData.ElapsedSinceLastJump) < .05 
		
		-- cooldown of .2 seconds between each move (wallrun and bounce)
		local passedCooldown = (currentOsClock - module.WallRunData.ElapsedSinceEnd) > .2
		
		--[[
			JUMP INPUT
		]]
		if 
			hasJumped
			and passedCooldown
			
		then
			--[[
				RAYCAST PROCESSING (NOT YET WALLRUNNING),
				
				the module.WallRunData.CollidedRayDirection set here will be used
				for the next raycasting during wallrun
			]]

			-- upwards
			local initRay = nil
			local initRayDirection = nil
			local initRunningDirection = nil
			local upwardsSucceeded = false
			
			if isCameraLookingUp then
				if frontRay then
					initRayDirection = (frontRay.Position - HRP.Position).Unit
					upwardsSucceeded = true -- initially update for actual raycast
				end

				if upwardsSucceeded then
					-- relies on module.WallRunData.RayDirection
					local upwardsRay = workspace:Raycast(
						HRP.Position + (-initRayDirection * 2),
						initRayDirection * 10,
						rayParams
					)

					upwardsSucceeded = (upwardsRay ~= nil) -- final update for upwardsSucceeded

					initRay = upwardsRay
					initRunningDirection = 0
				end
			end
			-- leftside or rightside
			if not upwardsSucceeded then
				initRay = sideRay

				if sideRay then
					-- relies on module.WallRunData.Ray
					initRayDirection = (sideRay.Position - HRP.Position).Unit

					initRunningDirection = (sideRay == rightRay) and 1 or -1
				end
			end
			
			module.WallRunData.CollidedRay = initRay
			module.WallRunData.CollidedRayDirection = initRayDirection
			module.WallRunData.RunningDirection = initRunningDirection
			
			--[[
				RESET JUMP COUNTER
			]]
			
			module.WallRunData.JumpInputResponded = true
			
			--[[
				VALIDATE RAYCASTS
			]]
			
			-- bounce move validation check
			if not module.WallRunData.DidBounceMove then
				if 
					module.WallRunData.CollidedRay
					and isCameraLookingUp
				then
					module.WallRunData.ElapsedSinceEnd = os.clock()

					HRP.AssemblyLinearVelocity = Vector3.new(0, 1, 0) 
						* config.Movesets.WallRun.BounceJumpDistance
						* math.max(1, (sharedData.CurrentSpeed / config.Movement.MaxSprintSpeed))

					module.WallRunData.DidBounceMove = true
					
					for _,animation in animatorModule.WallJump do
						animatorModule.Stop(animation)
					end
					animatorModule.Play(animatorModule.WallJump.BounceMove)
				end
				shouldReturn = true

			-- wallrun validation check
			else
				--[[
					isMoving, general movement condition using:
						isPressingMovementKey
						isSprinting
						module.WallRunData.Stamina
				]]
				local isPressingMovementKey = false
				if module.WallRunData.RunningDirection == 1 then
					if UIS:IsKeyDown(Enum.KeyCode.W) or UIS:IsKeyDown(Enum.KeyCode.D) then
						isPressingMovementKey = true
					end
				elseif module.WallRunData.RunningDirection == -1 then
					if UIS:IsKeyDown(Enum.KeyCode.W) or UIS:IsKeyDown(Enum.KeyCode.A) then
						isPressingMovementKey = true
					end
				elseif module.WallRunData.RunningDirection == 0 then
					if UIS:IsKeyDown(Enum.KeyCode.W) then
						isPressingMovementKey = true
					end
				end
				
				local isSprinting = (sharedData.CurrentSpeed and sharedData.CurrentSpeed >= config.Movement.MaxSprintSpeed)
				
				local isMoving = isPressingMovementKey -- general condition
					and isSprinting
					and module.WallRunData.Stamina > 0
				
				--[[
					elapsedEndTimeValidated, debounce using:
						module.WallRunData.ElapsedSinceEnd
				]]
				local elapsedEndTime = (os.clock() - module.WallRunData.ElapsedSinceEnd)
				local elapsedEndTimeValidated = false
				if module.WallRunData.WasJumping then
					elapsedEndTimeValidated = elapsedEndTime > .4
				else
					elapsedEndTimeValidated = elapsedEndTime > .05
				end
				
				--[[
					isElevated, easier to read than not bottomRay
				]]
				local isElevated = not bottomRay
				
				-- if return conditions met,
				if 
					not module.WallRunData.CollidedRay
					or not isMoving
					or not elapsedEndTimeValidated
					or not isElevated
					
				-- prevent wallrun
				then
					warn(not module.WallRunData.CollidedRay)
					warn(not isMoving) 
					warn(not elapsedEndTimeValidated)
					warn(not isElevated)
					module.WallRunData.ElapsedSinceEnd = os.clock()
					module.WallRunData.JumpInputResponded = true
					module.WallRunData.WasJumping = false	
					shouldReturn = true
					
				-- otherwise, initialize wallrun
				else
					module.WallRunData.IsFirstStepAtStart = true
				end
			end
		else
			module.WallRunData.WasJumping = false	
			shouldReturn = true
		end
	end
	
	--[[
		WALLRUN CODE
		
		if raycast validation succeeded, run wallrun code
	]]
	
	if 
		shouldReturn 
		or not module.WallRunData.CollidedRay -- just incase
	then -- return condition
		return
	end

	--[[
		STAMINA
	]]

	-- for module.StaminaAdd()
	if module.WallRunData._staminaAdd > 0 then
		module.WallRunData.Stamina = math.clamp(
			module.WallRunData.Stamina + module.WallRunData._staminaAdd,

			0, config.Movesets.WallRun.MaxStamina
		)
		module.WallRunData._staminaAdd = 0
	end

	-- actually setting .Stamina
	module.WallRunData.Stamina = math.clamp(
		module.WallRunData.Stamina - (config.Movesets.WallRun.StaminaDecrease * deltaTime),

		0, config.Movesets.WallRun.MaxStamina
	)

	-- upwards
	if module.WallRunData.RunningDirection == 0 then
		module.WallRunData.CollidedRayToSurfaceAxis = -module.WallRunData.CollidedRay.Normal
		module.WallRunData.RunningDirectionFrontAxis = CFrame.lookAt(
			Vector3.zero, 
			module.WallRunData.CollidedRayDirection
		).UpVector

		-- targetOrientation
		local frontX,frontY,frontZ = CFrame.lookAt(
			Vector3.zero, 
			-module.WallRunData.CollidedRay.Normal
		):ToOrientation()

		module.WallRunData.RunningDirectionOrientation = CFrame.Angles(frontX, frontY, frontZ)

		if not module.WallRunData.RunningDirectionLockVector then
			module.WallRunData.RunningDirectionLockVector = Vector3.new(HRP.Position.X, 0, HRP.Position.Z)
		end
		
	-- rightside or leftside
	else
		module.WallRunData.CollidedRayToSurfaceAxis = -module.WallRunData.CollidedRay.Normal

		local isRunningRightside = HRP.CFrame.RightVector:Dot(module.WallRunData.CollidedRayToSurfaceAxis) > 0

		-- frontAxis
		module.WallRunData.RunningDirectionFrontAxis = CFrame.lookAt(
			Vector3.zero, 
			module.WallRunData.CollidedRay.Normal
		).RightVector
		if HRPCFrame.LookVector:Dot(module.WallRunData.RunningDirectionFrontAxis) < 0 then
			module.WallRunData.RunningDirectionFrontAxis = -module.WallRunData.RunningDirectionFrontAxis
		end

		-- targetOrientation
		local frontX,frontY,frontZ = CFrame.lookAt(
			Vector3.zero, 
			module.WallRunData.RunningDirectionFrontAxis
		):ToOrientation()

		module.WallRunData.RunningDirectionOrientation = CFrame.Angles(frontX, frontY, frontZ)

		if not module.WallRunData.RunningDirectionLockVector then
			module.WallRunData.RunningDirectionLockVector = Vector3.new(0, HRP.Position.Y, 0)
		end
	end
	
	local relativeRayPosition = Vector3.new(
		module.WallRunData.RunningDirectionLockVector.X ~= 0 
			and module.WallRunData.RunningDirectionLockVector.X 
			
			or module.WallRunData.CollidedRay.Position.X, 

		module.WallRunData.RunningDirectionLockVector.Y ~= 0 
			and module.WallRunData.RunningDirectionLockVector.Y 
			
			or module.WallRunData.CollidedRay.Position.Y, 

		module.WallRunData.RunningDirectionLockVector.Z ~= 0 
			and module.WallRunData.RunningDirectionLockVector.Z 
			
			or module.WallRunData.CollidedRay.Position.Z
	)
	
	--[[
		orients player to face to forward direction of wallrun
	]]
	orientationAlign.CFrame = module.WallRunData.RunningDirectionOrientation

	--[[
		offsetVector is an applied offset at the first step of the wallrun
		because starting position may be skewered 
		when HRP.RightVector as raycast direction CAN be not
		perfectly parallel alongside the wall's surface direction (ray.Normal)
	]]
	local offsetVector = Vector3.zero
	if 
		module.WallRunData.IsFirstStep 
	then
		local offsetDot = (module.WallRunData.CollidedRay.Position - HRP.Position):Dot(-module.WallRunData.CollidedRay.Normal)
		offsetVector = (module.WallRunData.RunningDirectionFrontAxis * offsetDot)
	end

	--[[
		sets position of player to move forward in wallrun with the following offsets:
			offset to move forward
			offset away from wall so character isnt inside wall
			offset (via offsetVector) if applicable
	]]
	positionAlign.Position = relativeRayPosition 
		+ (module.WallRunData.RunningDirectionFrontAxis * (sharedData.CurrentSpeed * deltaTime))
		+ (-module.WallRunData.CollidedRayToSurfaceAxis * (module.WallRunData.RunningDirection == 0 and .5 or 1))
		+ offsetVector
	
	-- playing wallrun animations
	for _,animation in animatorModule.WallJump do
		animatorModule.Stop(animation)
	end
	if module.WallRunData.RunningDirection == 1 then
		animatorModule.Play(animatorModule.WallRunning.Right)
	elseif module.WallRunData.RunningDirection == -1 then
		animatorModule.Play(animatorModule.WallRunning.Left)
	elseif module.WallRunData.RunningDirection == 0 then
		animatorModule.Play(animatorModule.WallRunning.Up)
	end
	
	-- initialization
	if module.WallRunData.IsFirstStepAtStart then
		hum.AutoRotate = false

		module.WallRunData.ElapsedSinceStart = os.clock()
		module.WallRunData.ElapsedSinceEnd = nil

		module.WallRunData.IsFirstStep = false
		module.WallRunData.WasJumping = false	

		module.WallRunData.IsWallRunning = true

		module.WallRunData.DidBounceMove = false
		
		-- enable constraints
		orientationAlign.Enabled = true 
		positionAlign.Enabled = true 
		
		-- debounce
		module.WallRunData.IsFirstStepAtStart = false
	end
end

--[[
	since the wallrun animations dont loop a running animation
	but instead eventually transition to a falling animation
	with a marker for "exiting wallrun",
	
	i manually loop the anim by reversing the animation at the marker
	until wallrun is exited
]]
for _, wallRunAnimation: AnimationTrack in animatorModule.WallRunning do
	wallRunAnimation:GetMarkerReachedSignal("End"):Connect(function()
		if module.WallRunData.IsWallRunning then
			wallRunAnimation:AdjustSpeed(-1)
		end
	end)
end

-- update jump input, module.WallRunData.ElapsedSinceLastJump
UIS.InputBegan:Connect(function(input, isTyping)
	if isTyping then
		return
	end
	
	if input.KeyCode == Enum.KeyCode.Space then
		module.WallRunData.ElapsedSinceLastJump = os.clock()
	end
end)

return module
