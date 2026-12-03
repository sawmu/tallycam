package org.tallycam.android

import kotlinx.serialization.json.*
import org.junit.Assert.assertEquals
import org.junit.Test

class ProjectionTest {
    @Test fun sharedSnapshotAndDeltaTranscript() {
        val fixture = javaClass.getResourceAsStream("/sync-transcript.json")!!.bufferedReader().use {
            Json.parseToJsonElement(it.readText()).jsonObject
        }
        val key = "cameraState/" + fixture.string("cameraId")
        val projection = Projection()
        fixture.list("steps").forEachIndexed { index, step ->
            val result = runCatching { projection.apply(step.string("type"), step.getValue("payload").jsonObject) }
            assertEquals("Error at step " + index, "expectedError" in step, result.isFailure)
            assertEquals("Tally at step " + index, step.string("expectedTally"),
                projection.records[key]?.string("state") ?: "unknown")
        }
    }
}
