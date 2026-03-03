#ifndef VOLUMETRIC_FOG_INCLUDED
#define VOLUMETRIC_FOG_INCLUDED

#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Core.hlsl"
#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Lighting.hlsl"
#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Shadows.hlsl"
#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/DeclareDepthTexture.hlsl"

#pragma multi_compile _ _MAIN_LIGHT_SHADOWS _MAIN_LIGHT_SHADOWS_CASCADE _MAIN_LIGHT_SHADOWS_SCREEN
#pragma multi_compile _ _ADDITIONAL_LIGHT_SHADOWS

float HenyeyGreensteinPhase(float VdotL, float anisotropy)
{
    float g = anisotropy;
    float g2 = g * g;
    float denom = 1.0 + g2 - (2.0 * g * VdotL);
    return (1.0 - g2) / (4.0 * PI * denom * sqrt(denom));
}

void VolumetricFog_float(
    float2 ScreenUV, 
    float3 CameraPos, 
    float StepCount, 
    float StartDistance,   // <-- NEW INPUT
    float MaxDistance, 
    float Density, 
    float Anisotropy, 
    float3 FogBaseColor, 
    float3 AmbientLight, 
    out float3 FogColor, 
    out float Transmittance)
{
    // Default outputs
    FogColor = float3(0, 0, 0);
    Transmittance = 1.0;

    #ifndef SHADERGRAPH_PREVIEW

    // --- SETUP ---
    float deviceDepth = SampleSceneDepth(ScreenUV);
    float3 worldPos = ComputeWorldSpacePosition(ScreenUV, deviceDepth, UNITY_MATRIX_I_VP);
    
    float3 offsetToSurface = worldPos - CameraPos;
    float distanceToSurface = length(offsetToSurface);
    float3 rayDir = offsetToSurface / distanceToSurface;

    // --- DISTANCE BOUNDARIES ---
    // Where does the ray stop? (Either hitting an object, or hitting the max distance)
    float raymarchEnd = min(distanceToSurface, MaxDistance);
    
    // NEW: Where does the ray start? (Either the StartDistance, or the object if it's super close)
    float raymarchStart = min(distanceToSurface, StartDistance);
    
    // The actual distance we need to march through
    float marchLength = raymarchEnd - raymarchStart;

    // OPTIMIZATION: If the object (like the player) is closer than the StartDistance,
    // marchLength will be 0 or less. We completely skip the heavy loop!
    if (marchLength > 0.0)
    {
        // --- NOISE ---
        float2 pixelCoordinates = ScreenUV * _ScreenParams.xy;
        float noise = InterleavedGradientNoise(pixelCoordinates, (_Time.y * 60.0) % 60.0);

        // --- STEP CALCULATIONS ---
        // Notice we are dividing the marchLength, so all our steps are perfectly 
        // distributed ONLY in the active fog area!
        float rayStep = marchLength / StepCount;
        float rayStepNoise = rayStep * noise;
        float densityPerStep = Density * rayStep;

        Light mainLight = GetMainLight();
        float mainLight_VdotL = dot(rayDir, mainLight.direction);
        float phase = HenyeyGreensteinPhase(mainLight_VdotL, Anisotropy);

        float3 accumulatedLighting = float3(0,0,0);
        Transmittance = 1.0;

        // --- THE RAYMARCHING LOOP ---
        for (int i = 0; i < StepCount; ++i)
        {
            // Start stepping from the NEW raymarchStart position!
            float stepDistance = raymarchStart + (i * rayStep) + rayStepNoise;
            
            // Safety check: don't step into the geometry
            if (stepDistance > raymarchEnd) break;

            float3 stepPosition = CameraPos + (rayDir * stepDistance);

            // 1. Transmittance (Beer-Lambert)
            float stepTransmittance = exp(-densityPerStep);
            
            // 2. Scattering probability
            float stepScattering = 1.0 - stepTransmittance;

            // 3. Calculate Light hitting this point
            float3 stepLighting = float3(0,0,0);

            #if defined(_MAIN_LIGHT_SHADOWS) || defined(_MAIN_LIGHT_SHADOWS_CASCADE)
                float4 shadowCoord = TransformWorldToShadowCoord(stepPosition);
                float shadowAttenuation = MainLightRealtimeShadow(shadowCoord);
            #else
                float shadowAttenuation = 1.0;
            #endif

            stepLighting += (mainLight.color * shadowAttenuation) * phase;
            stepLighting += AmbientLight;

            // 4. INTEGRATION
            stepLighting *= stepScattering;
            accumulatedLighting += stepLighting * Transmittance;
            Transmittance *= stepTransmittance;

            if (Transmittance < 0.001)
            {
                Transmittance = 0.0;
                break;
            }
        }

        FogColor = accumulatedLighting * FogBaseColor;
    }

    #endif
}
#endif