package org.tallycam.android

import kotlinx.serialization.json.*
import org.junit.Assert.assertEquals
import org.junit.Test

class WireTest {
    @Test fun sharedFrameVectors() {
        val vectors = javaClass.getResourceAsStream("/frames.json")!!.bufferedReader().use {
            Json.parseToJsonElement(it.readText()).jsonArray
        }
        for (entry in vectors) {
            val vector = entry.jsonObject
            val raw = vector["raw"]?.jsonPrimitive?.content ?: vector.getValue("frame").toString()
            val result = runCatching { Wire.decode(raw, vector.string("origin")) }
            assertEquals(vector.string("name") + " " + result.exceptionOrNull(),
                vector.string("expected") == "accept", result.isSuccess)
        }
    }
}
